//! device_link —— 手机 ↔ 手机局域网互联的 Rust 核心（纯计算，零 I/O）。
//!
//! 【分工】Rust 负责协议与状态机，Dart 只做 socket I/O + UI：
//!   · 发现报文编解码（扁平 JSON，手写，零依赖）
//!   · 设备注册表：去重 + TTL 过期剔除
//!   · 配对码生成/校验
//!
//! 【为什么协议在 Rust】主人 2026-12-14 指令：后端逻辑多用 Rust。
//!   协议一旦定死，两台手机必须逐字节一致 —— 放 Rust 里有类型约束和单测兜底，
//!   比散在 Dart UI 里可靠。
//!
//! 【配对安全级别】第一版是 HMAC 风格的 6 位码确认（非 SPAKE2）。
//!   局域网同 WiFi 场景够用；防不了主动中间人。原版 Operit2 V2 用 SPAKE2，
//!   后续要升级时只替换 pair_* 三个函数，不动发现协议。

#![allow(non_snake_case, dead_code, unused_imports)]

use std::collections::HashMap;
use std::ffi::{c_char, c_int, CString};

/// 发现报文当前版本。
const HELLO_VERSION: i32 = 1;

// ---------------------------------------------------------------- JSON 小工具（零依赖）

fn json_str(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// 从一个扁平 JSON 里取字符串字段（只认 "key":"value" 形式，够我们的报文用）。
fn json_get_str(json: &str, key: &str) -> String {
    let needle = format!("\"{}\"", key);
    let Some(pos) = json.find(&needle) else { return String::new() };
    let rest = &json[pos + needle.len()..];
    let Some(colon) = rest.find(':') else { return String::new() };
    let rest = rest[colon + 1..].trim_start();
    if !rest.starts_with('"') {
        return String::new();
    }
    let bytes = rest.as_bytes();
    let mut i = 1;
    let mut out = String::new();
    while i < bytes.len() {
        match bytes[i] {
            b'\\' if i + 1 < bytes.len() => {
                i += 1;
                match bytes[i] {
                    b'n' => out.push('\n'),
                    b'r' => out.push('\r'),
                    b't' => out.push('\t'),
                    b'"' => out.push('"'),
                    b'\\' => out.push('\\'),
                    other => out.push(other as char),
                }
                i += 1;
            }
            b'"' => break,
            _ => {
                // 中文是多字节，按 char 推进而不是按 byte
                let ch = rest[i..].chars().next().unwrap();
                out.push(ch);
                i += ch.len_utf8();
            }
        }
    }
    out
}

/// 取整数字段。
fn json_get_i64(json: &str, key: &str) -> i64 {
    let needle = format!("\"{}\"", key);
    let Some(pos) = json.find(&needle) else { return 0 };
    let rest = &json[pos + needle.len()..];
    let Some(colon) = rest.find(':') else { return 0 };
    let rest = rest[colon + 1..].trim_start();
    let num: String = rest.chars().take_while(|c| c.is_ascii_digit() || *c == '-').collect();
    num.parse().unwrap_or(0)
}

// ---------------------------------------------------------------- 设备模型

#[derive(Clone, Debug)]
struct Device {
    id: String,
    name: String,
    ip: String,
    port: i64,
    last_seen: i64,
}

impl Device {
    fn to_json(&self) -> String {
        format!(
            "{{\"v\":{},\"id\":{},\"name\":{},\"ip\":{},\"port\":{},\"ts\":{}}}",
            HELLO_VERSION,
            json_str(&self.id),
            json_str(&self.name),
            json_str(&self.ip),
            self.port,
            self.last_seen
        )
    }
    fn from_json(json: &str) -> Option<Device> {
        let v = json_get_i64(json, "v");
        if v != HELLO_VERSION as i64 {
            return None; // 版本不兼容，忽略
        }
        let id = json_get_str(json, "id");
        if id.is_empty() {
            return None;
        }
        Some(Device {
            id,
            name: {
                let n = json_get_str(json, "name");
                if n.is_empty() { "未命名设备".to_string() } else { n }
            },
            ip: json_get_str(json, "ip"),
            port: {
                let p = json_get_i64(json, "port");
                if p > 0 { p } else { 18899 }
            },
            last_seen: json_get_i64(json, "ts"),
        })
    }
}

// ---------------------------------------------------------------- 设备注册表

/// 全局设备表（Dart 每轮发现把收到的报文喂进来，这里负责去重/更新/过期剔除）。
struct Registry {
    devices: HashMap<String, Device>,
    ttl_ms: i64,
}

impl Registry {
    fn new() -> Self {
        Registry { devices: HashMap::new(), ttl_ms: 12_000 }
    }

    /// 喂入一条发现报文。返回 true=新设备/有更新（Dart 可据此刷 UI）。
    fn ingest(&mut self, json: &str, local_id: &str, now_ms: i64) -> bool {
        let Some(mut d) = Device::from_json(json) else { return false };
        if d.id == local_id {
            return false; // 忽略自己
        }
        d.last_seen = now_ms;
        let is_new = !self.devices.contains_key(&d.id);
        let changed = is_new || self.devices.get(&d.id).map(|old| {
            old.name != d.name || old.ip != d.ip || old.port != d.port
        }).unwrap_or(false);
        self.devices.insert(d.id.clone(), d);
        changed
    }

    /// 剔除超过 TTL 没再收到的设备。返回是否被剔除过。
    fn prune(&mut self, now_ms: i64) -> bool {
        let before = self.devices.len();
        self.devices.retain(|_, d| now_ms - d.last_seen <= self.ttl_ms);
        before != self.devices.len()
    }

    /// 导出当前设备列表为 JSON 数组（按 id 排序，UI 显示稳定）。
    fn snapshot_json(&self) -> String {
        let mut list: Vec<&Device> = self.devices.values().collect();
        list.sort_by(|a, b| a.id.cmp(&b.id));
        let parts: Vec<String> = list.iter().map(|d| d.to_json()).collect();
        format!("[{}]", parts.join(","))
    }
}

/// 用 Mutex 包一层，避免 static mut 的 UB（Rust 2024 起直接报错）。
/// Dart 单 isolate 顺序调用，实际不会竞争，但 Mutex 让内存模型正确。
static REGISTRY: std::sync::Mutex<Option<Registry>> = std::sync::Mutex::new(None);

fn registry_with<T>(f: impl FnOnce(&mut Registry) -> T) -> T {
    let mut guard = REGISTRY.lock().unwrap_or_else(|e| e.into_inner());
    if guard.is_none() {
        *guard = Some(Registry::new());
    }
    f(guard.as_mut().unwrap())
}

// ---------------------------------------------------------------- 配对码（第一版：确定性 hash 确认）

/// 从两个设备 ID + 一个共享秘密材料，算一个 6 位确认码。
/// 第一版用 FNV-1a hash（非加密级，局域网够用）。后续升级 SPAKE2 只换这里。
fn pair_code(device_a: &str, device_b: &str, salt: &str) -> String {
    let mut sorted = [device_a, device_b];
    sorted.sort(); // 双方算出的码必须一致 → 与顺序无关
    let seed = format!("{}|{}|{}", sorted[0], sorted[1], salt);
    let mut h: u64 = 0xcbf29ce484222325;
    for b in seed.bytes() {
        h ^= b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    format!("{:06}", (h % 1_000_000) as u64)
}

// ---------------------------------------------------------------- 配对表（持久化的内存镜像）

/// 已配对设备（Dart 负责落 SharedPreferences，Rust 管结构与查询）。
#[derive(Clone, Debug)]
struct PairedDevice {
    id: String,
    name: String,
    ip: String,
    port: i64,
    paired_at: i64,
}

impl PairedDevice {
    fn to_json(&self) -> String {
        format!(
            "{{\"id\":{},\"name\":{},\"ip\":{},\"port\":{},\"pairedAt\":{}}}",
            json_str(&self.id), json_str(&self.name), json_str(&self.ip),
            self.port, self.paired_at
        )
    }
    fn from_json(json: &str) -> Option<PairedDevice> {
        let id = json_get_str(json, "id");
        if id.is_empty() { return None; }
        Some(PairedDevice {
            id,
            name: {
                let n = json_get_str(json, "name");
                if n.is_empty() { "未命名".to_string() } else { n }
            },
            ip: json_get_str(json, "ip"),
            port: { let p = json_get_i64(json, "port"); if p > 0 { p } else { 18900 } },
            paired_at: json_get_i64(json, "pairedAt"),
        })
    }
}

static PAIRED: std::sync::Mutex<Option<HashMap<String, PairedDevice>>> = std::sync::Mutex::new(None);

fn paired_with<T>(f: impl FnOnce(&mut HashMap<String, PairedDevice>) -> T) -> T {
    let mut guard = PAIRED.lock().unwrap_or_else(|e| e.into_inner());
    if guard.is_none() { *guard = Some(HashMap::new()); }
    f(guard.as_mut().unwrap())
}

// ---------------------------------------------------------------- 文件传输入境状态机

/// 一次文件接收的进度：收到哪些块、总共几块。
struct TransferState {
    total: i64,
    got: std::collections::HashSet<i64>,
}

static TRANSFERS: std::sync::Mutex<Option<HashMap<String, TransferState>>> = std::sync::Mutex::new(None);

fn transfers_with<T>(f: impl FnOnce(&mut HashMap<String, TransferState>) -> T) -> T {
    let mut guard = TRANSFERS.lock().unwrap_or_else(|e| e.into_inner());
    if guard.is_none() { *guard = Some(HashMap::new()); }
    f(guard.as_mut().unwrap())
}

// ---------------------------------------------------------------- C ABI

/// 造一条发现广播报文。ids: 本机 id；name: 本机名；ip: 本机局域网 IP；port: 监听端口；ts: 毫秒时间戳。
#[no_mangle]
pub unsafe extern "C" fn dl_build_hello(
    id_ptr: *const c_char, name_ptr: *const c_char, ip_ptr: *const c_char,
    port: c_int, ts: i64,
) -> *mut c_char {
    if id_ptr.is_null() || name_ptr.is_null() || ip_ptr.is_null() {
        return CString::new("").unwrap().into_raw();
    }
    let id = std::ffi::CStr::from_ptr(id_ptr).to_string_lossy();
    let name = std::ffi::CStr::from_ptr(name_ptr).to_string_lossy();
    let ip = std::ffi::CStr::from_ptr(ip_ptr).to_string_lossy();
    let d = Device {
        id: id.to_string(), name: name.to_string(), ip: ip.to_string(),
        port: port as i64, last_seen: ts,
    };
    CString::new(d.to_json()).unwrap().into_raw()
}

/// 喂入一条收到的广播报文。返回 1=设备列表有变化（刷 UI），0=无变化。
#[no_mangle]
pub unsafe extern "C" fn dl_ingest_hello(
    json_ptr: *const c_char, local_id_ptr: *const c_char, now_ms: i64,
) -> c_int {
    if json_ptr.is_null() || local_id_ptr.is_null() { return 0; }
    let json = std::ffi::CStr::from_ptr(json_ptr).to_string_lossy();
    let local_id = std::ffi::CStr::from_ptr(local_id_ptr).to_string_lossy();
    if registry_with(|r| r.ingest(&json, &local_id, now_ms)) { 1 } else { 0 }
}

/// 剔除过期设备。返回 1=有剔除，0=无。
#[no_mangle]
pub unsafe extern "C" fn dl_prune(now_ms: i64) -> c_int {
    if registry_with(|r| r.prune(now_ms)) { 1 } else { 0 }
}

/// 导出设备列表 JSON 数组。调用方负责 dl_free。
#[no_mangle]
pub unsafe extern "C" fn dl_list_devices() -> *mut c_char {
    let json = registry_with(|r| r.snapshot_json());
    CString::new(json).unwrap().into_raw()
}

/// 生成配对确认码。a_ptr/b_ptr/salt_ptr 都是 C 字符串。
#[no_mangle]
pub unsafe extern "C" fn dl_pair_code(
    a_ptr: *const c_char, b_ptr: *const c_char, salt_ptr: *const c_char,
) -> *mut c_char {
    if a_ptr.is_null() || b_ptr.is_null() || salt_ptr.is_null() {
        return CString::new("").unwrap().into_raw();
    }
    let a = std::ffi::CStr::from_ptr(a_ptr).to_string_lossy();
    let b = std::ffi::CStr::from_ptr(b_ptr).to_string_lossy();
    let salt = std::ffi::CStr::from_ptr(salt_ptr).to_string_lossy();
    CString::new(pair_code(&a, &b, &salt)).unwrap().into_raw()
}

/// 释放上面任何函数返回的 C 字符串。
#[no_mangle]
pub unsafe extern "C" fn dl_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

// ---- 配对表 C ABI ----

/// 添加/更新一个已配对设备。返回 1=成功。
#[no_mangle]
pub unsafe extern "C" fn dl_pair_add(
    id_ptr: *const c_char, name_ptr: *const c_char, ip_ptr: *const c_char,
    port: c_int, paired_at: i64,
) -> c_int {
    if id_ptr.is_null() || name_ptr.is_null() || ip_ptr.is_null() { return 0; }
    let id = std::ffi::CStr::from_ptr(id_ptr).to_string_lossy().to_string();
    let d = PairedDevice {
        id,
        name: std::ffi::CStr::from_ptr(name_ptr).to_string_lossy().to_string(),
        ip: std::ffi::CStr::from_ptr(ip_ptr).to_string_lossy().to_string(),
        port: if port > 0 { port as i64 } else { 18900 },
        paired_at,
    };
    paired_with(|m| { m.insert(d.id.clone(), d); });
    1
}

/// 移除一个已配对设备。返回 1=确实移除了。
#[no_mangle]
pub unsafe extern "C" fn dl_pair_remove(id_ptr: *const c_char) -> c_int {
    if id_ptr.is_null() { return 0; }
    let id = std::ffi::CStr::from_ptr(id_ptr).to_string_lossy().to_string();
    paired_with(|m| m.remove(&id).is_some()) as c_int
}

/// 是否已配对。
#[no_mangle]
pub unsafe extern "C" fn dl_pair_has(id_ptr: *const c_char) -> c_int {
    if id_ptr.is_null() { return 0; }
    let id = std::ffi::CStr::from_ptr(id_ptr).to_string_lossy().to_string();
    paired_with(|m| m.contains_key(&id)) as c_int
}

/// 导出已配对设备 JSON 数组。
#[no_mangle]
pub unsafe extern "C" fn dl_pair_list() -> *mut c_char {
    let json = paired_with(|m| {
        let mut list: Vec<&PairedDevice> = m.values().collect();
        list.sort_by(|a, b| a.paired_at.cmp(&b.paired_at));
        format!("[{}]", list.iter().map(|d| d.to_json()).collect::<Vec<_>>().join(","))
    });
    CString::new(json).unwrap().into_raw()
}

// ---- RPC 报文（点对点调用：ping / terminal / file 等，长度前缀帧的 payload）

/// 造一条 RPC 请求 JSON：{"kind":"req","id":"...","method":"...","params":"..."}
#[no_mangle]
pub unsafe extern "C" fn dl_rpc_request(
    id_ptr: *const c_char, method_ptr: *const c_char, params_ptr: *const c_char,
) -> *mut c_char {
    if id_ptr.is_null() || method_ptr.is_null() || params_ptr.is_null() {
        return CString::new("").unwrap().into_raw();
    }
    let id = std::ffi::CStr::from_ptr(id_ptr).to_string_lossy();
    let method = std::ffi::CStr::from_ptr(method_ptr).to_string_lossy();
    let params = std::ffi::CStr::from_ptr(params_ptr).to_string_lossy();
    let json = format!(
        "{{\"kind\":\"req\",\"id\":{},\"method\":{},\"params\":{}}}",
        json_str(&id), json_str(&method), json_str(&params)
    );
    CString::new(json).unwrap().into_raw()
}

/// 造一条 RPC 响应 JSON：{"kind":"resp","id":"...","ok":true/false,"result":"..."}
#[no_mangle]
pub unsafe extern "C" fn dl_rpc_response(
    id_ptr: *const c_char, ok: c_int, result_ptr: *const c_char,
) -> *mut c_char {
    if id_ptr.is_null() || result_ptr.is_null() {
        return CString::new("").unwrap().into_raw();
    }
    let id = std::ffi::CStr::from_ptr(id_ptr).to_string_lossy();
    let result = std::ffi::CStr::from_ptr(result_ptr).to_string_lossy();
    let json = format!(
        "{{\"kind\":\"resp\",\"id\":{},\"ok\":{},\"result\":{}}}",
        json_str(&id), if ok != 0 { "true" } else { "false" }, json_str(&result)
    );
    CString::new(json).unwrap().into_raw()
}

/// 解析 RPC 报文，取出 id 字段（用于配对请求/响应对应）。
#[no_mangle]
pub unsafe extern "C" fn dl_rpc_id(json_ptr: *const c_char) -> *mut c_char {
    if json_ptr.is_null() { return CString::new("").unwrap().into_raw(); }
    let json = std::ffi::CStr::from_ptr(json_ptr).to_string_lossy();
    CString::new(json_get_str(&json, "id")).unwrap().into_raw()
}

// ---- 文件分块状态机 C ABI

/// 初始化一个文件接收：transferId → 总块数。
#[no_mangle]
pub unsafe extern "C" fn dl_transfer_begin(
    tid_ptr: *const c_char, total: c_int,
) -> c_int {
    if tid_ptr.is_null() || total <= 0 { return 0; }
    let tid = std::ffi::CStr::from_ptr(tid_ptr).to_string_lossy().to_string();
    transfers_with(|m| {
        m.insert(tid, TransferState { total: total as i64, got: std::collections::HashSet::new() });
    });
    1
}

/// 收到一块：返回 1=该块是新的，0=重复。
#[no_mangle]
pub unsafe extern "C" fn dl_transfer_got(
    tid_ptr: *const c_char, chunk: c_int,
) -> c_int {
    if tid_ptr.is_null() || chunk < 0 { return 0; }
    let tid = std::ffi::CStr::from_ptr(tid_ptr).to_string_lossy().to_string();
    transfers_with(|m| {
        match m.get_mut(&tid) {
            Some(st) => st.got.insert(chunk as i64) as c_int,
            None => 0,
        }
    })
}

/// 返回 1=全部块收齐。
#[no_mangle]
pub unsafe extern "C" fn dl_transfer_done(tid_ptr: *const c_char) -> c_int {
    if tid_ptr.is_null() { return 0; }
    let tid = std::ffi::CStr::from_ptr(tid_ptr).to_string_lossy().to_string();
    transfers_with(|m| {
        m.get(&tid).map(|st| st.got.len() as i64 >= st.total).unwrap_or(false) as c_int
    })
}

/// 返回当前进度 JSON：{"got":N,"total":M}。
#[no_mangle]
pub unsafe extern "C" fn dl_transfer_progress(tid_ptr: *const c_char) -> *mut c_char {
    if tid_ptr.is_null() { return CString::new("").unwrap().into_raw(); }
    let tid = std::ffi::CStr::from_ptr(tid_ptr).to_string_lossy().to_string();
    let json = transfers_with(|m| {
        m.get(&tid).map(|st| format!("{{\"got\":{},\"total\":{}}}", st.got.len(), st.total))
            .unwrap_or_else(|| "{\"got\":0,\"total\":0}".to_string())
    });
    CString::new(json).unwrap().into_raw()
}

// ---------------------------------------------------------------- TCP 帧编解码（Rust 负责，零依赖）
//
// 【帧格式】4 字节大端长度 + UTF-8 JSON payload。
// 【为什么搬进 Rust】主人 2026-12-14 指令：长连拆帧/封帧/粘包是协议逻辑，归 Rust。
//   crate 零依赖不引 tokio，socket I/O 留 Dart，但字节→帧全在这里：
//     · dl_frame_push: Dart 喂收到的字节，Rust 处理粘包/半包
//     · dl_frame_take: Dart 逐条取完整帧 JSON
//     · dl_frame_wrap: Dart 给 payload，Rust 生成完整帧字节

struct FrameDecoder {
    buf: Vec<u8>,
    frames: std::collections::VecDeque<String>,
}

impl FrameDecoder {
    fn new() -> Self {
        FrameDecoder { buf: Vec::new(), frames: std::collections::VecDeque::new() }
    }
    /// 喂入新字节，解析所有完整帧，返回待取帧数。
    fn push(&mut self, data: &[u8]) -> usize {
        self.buf.extend_from_slice(data);
        loop {
            if self.buf.len() < 4 { break; }
            let len = ((self.buf[0] as usize) << 24)
                | ((self.buf[1] as usize) << 16)
                | ((self.buf[2] as usize) << 8)
                | (self.buf[3] as usize);
            if len > 8 * 1024 * 1024 { // 防呆：单帧超 8MB 视为坏帧，清缓冲
                self.buf.clear();
                break;
            }
            if self.buf.len() < 4 + len { break; } // 半包，等下次
            let payload = String::from_utf8_lossy(&self.buf[4..4 + len]).to_string();
            self.frames.push_back(payload);
            self.buf.drain(0..4 + len);
        }
        self.frames.len()
    }
    fn take(&mut self) -> Option<String> { self.frames.pop_front() }
}

/// 每条连接一个解码器（key = 连接标识），避免 server/client 粘包状态串台。
static FRAME_RX: std::sync::Mutex<Option<HashMap<String, FrameDecoder>>> = std::sync::Mutex::new(None);

fn frame_rx<T>(key: &str, f: impl FnOnce(&mut FrameDecoder) -> T) -> T {
    let mut guard = FRAME_RX.lock().unwrap_or_else(|e| e.into_inner());
    if guard.is_none() { *guard = Some(HashMap::new()); }
    let map = guard.as_mut().unwrap();
    if !map.contains_key(key) {
        map.insert(key.to_string(), FrameDecoder::new());
    }
    f(map.get_mut(key).unwrap())
}

/// 喂入某条连接的 TCP 字节。key_ptr = 连接标识（如 "s:ip:port" / "c:id"）。
/// 返回当前可取的完整帧数。
#[no_mangle]
pub unsafe extern "C" fn dl_frame_push(
    key_ptr: *const c_char, ptr: *const u8, len: c_int,
) -> c_int {
    if key_ptr.is_null() || ptr.is_null() || len <= 0 { return 0; }
    let key = std::ffi::CStr::from_ptr(key_ptr).to_string_lossy().to_string();
    let data = std::slice::from_raw_parts(ptr, len as usize);
    frame_rx(&key, |d| d.push(data)) as c_int
}

/// 取某条连接的一条完整帧 JSON。没有返回空串。调用方 dl_free。
#[no_mangle]
pub unsafe extern "C" fn dl_frame_take(key_ptr: *const c_char) -> *mut c_char {
    if key_ptr.is_null() { return CString::new("").unwrap().into_raw(); }
    let key = std::ffi::CStr::from_ptr(key_ptr).to_string_lossy().to_string();
    let s = frame_rx(&key, |d| d.take().unwrap_or_default());
    CString::new(s).unwrap_or_else(|_| CString::new("").unwrap()).into_raw()
}

/// 连接关闭时丢弃它的解码器状态。
#[no_mangle]
pub unsafe extern "C" fn dl_frame_close(key_ptr: *const c_char) {
    if key_ptr.is_null() { return; }
    let key = std::ffi::CStr::from_ptr(key_ptr).to_string_lossy().to_string();
    let mut guard = FRAME_RX.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(map) = guard.as_mut() { map.remove(&key); }
}

/// 封帧：payload → [4字节大端长度 + payload] 写入 out。返回字节数，out 太小返回 -1。
#[no_mangle]
pub unsafe extern "C" fn dl_frame_wrap(
    payload_ptr: *const c_char, out_ptr: *mut u8, out_cap: c_int,
) -> c_int {
    if payload_ptr.is_null() || out_ptr.is_null() || out_cap < 0 { return -1; }
    let payload = std::ffi::CStr::from_ptr(payload_ptr).to_bytes();
    let total = 4 + payload.len();
    if total > out_cap as usize { return -1; }
    let out = std::slice::from_raw_parts_mut(out_ptr, total);
    let n = payload.len();
    out[0] = ((n >> 24) & 0xFF) as u8;
    out[1] = ((n >> 16) & 0xFF) as u8;
    out[2] = ((n >> 8) & 0xFF) as u8;
    out[3] = (n & 0xFF) as u8;
    out[4..].copy_from_slice(payload);
    total as c_int
}

#[no_mangle]
pub extern "C" fn dl_version() -> c_int { 3 }

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hello_roundtrip() {
        let d = Device {
            id: "dev-123".into(), name: "主人的手机".into(), ip: "192.168.1.7".into(),
            port: 18899, last_seen: 1000,
        };
        let json = d.to_json();
        let back = Device::from_json(&json).unwrap();
        assert_eq!(back.id, d.id);
        assert_eq!(back.name, d.name);
        assert_eq!(back.ip, d.ip);
        assert_eq!(back.port, d.port);
    }

    #[test]
    fn registry_dedup_and_ttl() {
        {
            let mut r = Registry::new();
            let hello = r#"{"v":1,"id":"A","name":"甲","ip":"1.2.3.4","port":18899,"ts":1000}"#;
            assert!(r.ingest(hello, "ME", 1000));
            assert!(!r.ingest(hello, "ME", 1100)); // 同设备不算变化
            assert!(r.ingest(r#"{"v":1,"id":"B","name":"乙","ip":"1.2.3.5","port":18899,"ts":1100}"#, "ME", 1100));
            assert_eq!(r.devices.len(), 2);
            assert!(!r.prune(12_000));
            assert!(r.prune(20_000)); // 都过期了
            assert_eq!(r.devices.len(), 0);
        }
    }

    #[test]
    fn pair_code_symmetric() {
        let ab = pair_code("A", "B", "salt");
        let ba = pair_code("B", "A", "salt");
        assert_eq!(ab, ba, "配对码必须与顺序无关");
        assert_eq!(ab.len(), 6);
    }

    #[test]
    fn paired_device_roundtrip() {
        let d = PairedDevice {
            id: "dev-9".into(), name: "主人的备用机".into(), ip: "192.168.1.9".into(),
            port: 18900, paired_at: 12345,
        };
        let json = d.to_json();
        let back = PairedDevice::from_json(&json).unwrap();
        assert_eq!(back.id, d.id);
        assert_eq!(back.name, d.name);
        assert_eq!(back.paired_at, d.paired_at);
    }

    #[test]
    fn rpc_wire_shape() {
        let req = format!(
            "{{\"kind\":\"req\",\"id\":{},\"method\":{},\"params\":{}}}",
            json_str("r1"), json_str("terminal"), json_str("{\"cmd\":\"ls\"}")
        );
        assert!(req.contains("\"kind\":\"req\""));
        assert_eq!(json_get_str(&req, "method"), "terminal");
        assert_eq!(json_get_str(&req, "id"), "r1");
    }

    #[test]
    fn frame_decoder_half_and_sticky() {
        let mut d = FrameDecoder::new();
        // 手写两帧: "hi"(2) + "hey"(3)
        let frame = |s: &str| -> Vec<u8> {
            let mut v = vec![0, 0, 0, s.len() as u8];
            v.extend_from_slice(s.as_bytes());
            v
        };
        let f1 = frame("hi");
        let f2 = frame("hey");
        // 半包：先喂 3 字节（不足一帧）
        assert_eq!(d.push(&f1[..3]), 0);
        // 补齐 f1 + f2 粘在一起
        let mut both = f1[3..].to_vec();
        both.extend_from_slice(&f2);
        assert_eq!(d.push(&both), 2);
        assert_eq!(d.take().unwrap(), "hi");
        assert_eq!(d.take().unwrap(), "hey");
        assert!(d.take().is_none());
    }

    #[test]
    fn transfer_state_machine() {
        let mut m: HashMap<String, TransferState> = HashMap::new();
        m.insert("t1".into(), TransferState {
            total: 3, got: std::collections::HashSet::new(),
        });
        let st = m.get_mut("t1").unwrap();
        assert!(st.got.insert(0));
        assert!(st.got.insert(1));
        assert!(!st.got.insert(1), "重复块应返回 false");
        assert!((st.got.len() as i64) < st.total, "2 块还没收齐 3 块");
        st.got.insert(2);
        assert!((st.got.len() as i64) >= st.total, "3 块收齐");
    }
}
