// ppt_engine —— Cocoon AI 全动画引擎（Rust 复刻 PowerPoint 动画时序）
//
// 【能力面】复刻 PowerPoint 动画三大类 17 种效果 + 3 种路径运动：
//   入场 appear / fade / fly_in(l,r,u,d) / wipe(l,r,u,d) / zoom_in / zoom_out /
//        bounce / split / float_in
//   强调 pulse / shake / spin / grow_shrink / flash
//   退场 fade_out / fly_out(l,r,u,d) / shrink / wipe_out
//   运动 path_line / path_circle / path_arc
// 【缓动】linear / ease_in / ease_out / ease_in_out / ease_out_back / bounce / spring
// 【时序】with_click / with_prev / after_prev / auto —— 与 PowerPoint 语义一致：
//   after_prev 排前一个动画结束点，with_prev 排前一个动画起点，auto 排幻灯片 0ms。
// 【协议】stdin 收一份 JSON：{"timeline":{...},"fps":60,"duration_ms":3000}
//         stdout 吐逐帧结果：{"frames":[{"t":0,"nodes":{"shape1":{"op":"draw","alpha":0.0,..}}}]}
//   两端通用：Android FFI(START/END 包裹 stdout) / 桌面 spawn 子进程 / 纯 Dart 采样兜底。
// 【单实例职责】不渲染任何 UI、不碰文件系统，纯函数式采样器 —— 崩了也不带崩宿主。
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::io::{self, BufRead, Write};

#[derive(Deserialize, Clone)]
pub struct AnimNode {
    pub id: String,
    pub kind: String, // entrance / emphasis / exit / motion
    pub effect: String,
    #[serde(default = "d_trigger")]
    pub trigger: String,
    #[serde(default)]
    pub delay_ms: u32,
    #[serde(default = "d_dur")]
    pub dur_ms: u32,
    #[serde(default)]
    pub dir: String, // l / r / u / d
    #[serde(default = "d_easing")]
    pub easing: String,
}
fn d_trigger() -> String { "with_click".into() }
fn d_dur() -> u32 { 500 }
fn d_easing() -> String { "ease_out".into() }

#[derive(Deserialize)]
pub struct Timeline {
    pub anims: Vec<AnimNode>,
}

#[derive(Deserialize)]
pub struct SampleRequest {
    pub timeline: Timeline,
    #[serde(default = "d_fps")]
    pub fps: u32,
    #[serde(default)]
    pub duration_ms: u64,
}
fn d_fps() -> u32 { 60 }

#[derive(Serialize, Clone)]
pub struct Frame {
    pub t: u64,
    pub nodes: serde_json::Value,
}

/// 时序展开：把 trigger 语义翻译成每个动画的绝对起点（ms）。
/// 规则（照 PowerPoint 计时窗格）：
///   auto        → 0
///   with_click  → 0（点击驱动，采样时由宿主传 cursor_ms 扣除；本引擎按整段时间线铺）
///   after_prev  → prev.start + prev.dur
///   with_prev   → prev.start
/// with_click 在整段时间线模式里视作接在 prev 结束之后（演示自动播放口径）。
pub fn expand_timeline(anims: &[AnimNode]) -> Vec<(u64, &AnimNode)> {
    let mut out: Vec<(u64, &AnimNode)> = Vec::with_capacity(anims.len());
    let mut prev_start: u64 = 0;
    let mut prev_end: u64 = 0;
    for a in anims {
        let start: u64 = match a.trigger.as_str() {
            "auto" => 0,
            "with_prev" => prev_start,
            "after_prev" => prev_end,
            _ => prev_end, // with_click：整段时间线下排在上一动画后
        } + a.delay_ms as u64;
        let end = start + a.dur_ms as u64;
        out.push((start, a));
        prev_start = start.max(prev_start);
        prev_end = end.max(prev_end);
    }
    out
}

fn clamp01(v: f64) -> f64 { v.max(0.0).min(1.0) }

pub fn ease(t: f64, kind: &str) -> f64 {
    let t = clamp01(t);
    match kind {
        "linear" => t,
        "ease_in" => t * t,
        "ease_out" => 1.0 - (1.0 - t) * (1.0 - t),
        "ease_in_out" => {
            if t < 0.5 { 2.0 * t * t } else { 1.0 - (-2.0 * t + 2.0).powi(2) / 2.0 }
        }
        "ease_out_back" => {
            let c1 = 1.70158_f64;
            let c3 = c1 + 1.0;
            1.0 + c3 * (t - 1.0).powi(3) + c1 * (t - 1.0).powi(2)
        }
        "bounce" => bounce(t),
        "spring" => {
            if t == 0.0 || t == 1.0 { t } else {
                1.0 - (-t * 24.0).exp() * (t * 12.5).cos()
            }
        }
        _ => t,
    }
}

fn bounce(mut t: f64) -> f64 {
    let n1 = 7.5625_f64;
    let d1 = 2.75_f64;
    if t < 1.0 / d1 { n1 * t * t }
    else if t < 2.0 / d1 { t -= 1.5 / d1; n1 * t * t + 0.75 }
    else if t < 2.5 / d1 { t -= 2.25 / d1; n1 * t * t + 0.9375 }
    else { t -= 2.625 / d1; n1 * t * t + 0.984375 }
}

fn dir_vec(dir: &str) -> (f64, f64) {
    match dir {
        "l" => (-1.0, 0.0),
        "r" => (1.0, 0.0),
        "u" => (0.0, -1.0),
        "d" => (0.0, 1.0),
        _ => (0.0, 1.0),
    }
}

const FLY_EMU: f64 = 1_200_000.0; // fly 全程位移 ≈1.31in

/// 单动画在 t_ms 时刻的视觉状态。op=hidden 表示尚未入场；op=draw 正常绘制。
pub fn sample_node(a: &AnimNode, t_ms: f64, start_ms: u64) -> serde_json::Value {
    let local = t_ms - start_ms as f64;
    if local < 0.0 {
        // 入场前默认不可见；强调/运动类不受影响
        return if a.kind == "entrance" {
            json!({"op": "hidden"})
        } else {
            json!({"op": "draw"})
        };
    }
    let p = ease(local / a.dur_ms as f64, &a.easing);
    let mut o = json!({"op": "draw", "alpha": 1.0, "translate": [0.0, 0.0], "scale": 1.0, "rotate": 0.0, "clip_w": 1.0});
    let (dx, dy) = dir_vec(&a.dir);
    match (a.kind.as_str(), a.effect.as_str()) {
        ("entrance", "appear") => {}
        ("entrance", "fade") => o["alpha"] = json!(p),
        ("entrance", "fly_in") => {
            o["alpha"] = json!(1.0);
            o["translate"] = json!([(1.0 - p) * dx * FLY_EMU, (1.0 - p) * dy * FLY_EMU]);
        }
        ("entrance", "float_in") => {
            o["alpha"] = json!(p);
            o["translate"] = json!([0.0, (1.0 - p) * 300_000.0]);
        }
        ("entrance", "wipe") => {
            o["clip_w"] = json!(p);
            o["wipe_dir"] = json!(a.dir);
        }
        ("entrance", "zoom_in") => { o["scale"] = json!(0.2 + 0.8 * p); o["alpha"] = json!(p); }
        ("entrance", "zoom_out") => { o["scale"] = json!(3.0 - 2.0 * p); o["alpha"] = json!(p); }
        ("entrance", "bounce") => {
            o["scale"] = json!(0.3 + 0.7 * p);
            o["alpha"] = json!(clamp01(p * 3.0));
        }
        ("entrance", "split") => { o["split"] = json!(p); }
        ("emphasis", "pulse") => {
            let s = 1.0 + 0.15 * (p * std::f64::consts::PI).sin();
            o["scale"] = json!(s);
        }
        ("emphasis", "shake") => {
            let amp = (1.0 - p) * 80_000.0;
            o["translate"] = json!([amp * (local / 40.0).sin(), 0.0]);
        }
        ("emphasis", "spin") => { o["rotate"] = json!(p * 360.0); }
        ("emphasis", "grow_shrink") => { o["scale"] = json!(1.0 + 0.25 * (p * std::f64::consts::PI).sin()); }
        ("emphasis", "flash") => {
            o["alpha"] = json!(if (p * 6.0).floor() as i32 % 2 == 0 { 1.0 } else { 0.25 });
        }
        ("exit", "fade_out") => o["alpha"] = json!(1.0 - p),
        ("exit", "fly_out") => {
            o["translate"] = json!([p * dx * FLY_EMU, p * dy * FLY_EMU]);
            o["alpha"] = json!(1.0 - p * 0.4);
        }
        ("exit", "shrink") => { o["scale"] = json!(1.0 - p); o["alpha"] = json!(1.0 - p); }
        ("exit", "wipe_out") => { o["clip_w"] = json!(1.0 - p); o["wipe_dir"] = json!(a.dir); }
        ("motion", "path_line") => { o["translate"] = json!([p * 2_000_000.0, p * 1_000_000.0]); }
        ("motion", "path_circle") => {
            let r = 900_000.0;
            let ang = p * 2.0 * std::f64::consts::PI;
            o["translate"] = json!([r * (ang.cos() - 1.0), r * ang.sin()]);
        }
        ("motion", "path_arc") => {
            o["translate"] = json!([p * 1_500_000.0, -(p * std::f64::consts::PI).sin() * 600_000.0]);
        }
        _ => {}
    }
    o
}

pub fn sample(req: &SampleRequest) -> Vec<Frame> {
    let dur = if req.duration_ms > 0 {
        req.duration_ms
    } else {
        expand_timeline(&req.timeline.anims).iter().map(|(s, a)| s + a.dur_ms as u64).max().unwrap_or(0)
    };
    let steps = ((dur * req.fps as u64) / 1000).max(1);
    let tl = expand_timeline(&req.timeline.anims);
    let mut frames = Vec::with_capacity(steps as usize + 1);
    for i in 0..=steps {
        let t = (i * dur) / steps;
        let mut nodes = serde_json::Map::new();
        for (start, a) in &tl {
            nodes.insert(a.id.clone(), sample_node(a, t as f64, *start));
        }
        frames.push(Frame { t, nodes: serde_json::Value::Object(nodes) });
    }
    frames
}

/// FFI 入口：宿主传 JSON 指针，返回已分配的 JSON 结果指针（free_result 释放）。
#[no_mangle]
pub extern "C" fn ppt_sample(input_json: *const std::os::raw::c_char) -> *mut std::os::raw::c_char {
    unsafe {
        let cstr = std::ffi::CStr::from_ptr(input_json);
        let s = cstr.to_str().unwrap_or("{}");
        let resp: serde_json::Value = match serde_json::from_str::<SampleRequest>(s) {
            Ok(req) => json!({ "ok": true, "frames": sample(&req) }),
            Err(e) => json!({ "ok": false, "error": e.to_string() }),
        };
        let out = std::ffi::CString::new(resp.to_string()).unwrap();
        out.into_raw()
    }
}

#[no_mangle]
pub extern "C" fn ppt_free_result(ptr: *mut std::os::raw::c_char) {
    if !ptr.is_null() {
        unsafe { drop(std::ffi::CString::from_raw(ptr)); }
    }
}

/// 子进程主循环：stdin 每行一份请求 JSON，逐行回写结果。
pub fn run_stdin() {
    let stdin = io::stdin();
    for line in stdin.lock().lines() {
        let line = line.unwrap_or_default();
        if line.trim().is_empty() { continue; }
        let resp: serde_json::Value = match serde_json::from_str::<SampleRequest>(&line) {
            Ok(req) => json!({ "ok": true, "frames": sample(&req) }),
            Err(e) => json!({ "ok": false, "error": e.to_string() }),
        };
        let mut out = io::stdout();
        writeln!(out, "{}", resp).ok();
        out.flush().ok();
    }
}

/// 桌面端 CLI 入口：
///   · 文件参数模式（Dart 的 Process.runSync 没有 stdin 参数，走这个）：
///       ppt_engine <请求.json> [结果.json]
///     读请求文件 → 采样 → 结果写 stdout（给了第二参数则写该文件）。
///   · 无参数：回退 stdin 行循环（交互/管道用）。
pub fn run_cli() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() >= 2 {
        match std::fs::read_to_string(&args[1]) {
            Ok(s) => {
                let resp: serde_json::Value = match serde_json::from_str::<SampleRequest>(&s) {
                    Ok(req) => json!({ "ok": true, "frames": sample(&req) }),
                    Err(e) => json!({ "ok": false, "error": e.to_string() }),
                };
                let text = resp.to_string();
                if args.len() >= 3 {
                    if let Err(e) = std::fs::write(&args[2], &text) {
                        eprintln!("write {}: {}", args[2], e);
                        std::process::exit(2);
                    }
                } else {
                    println!("{}", text);
                }
                return;
            }
            Err(e) => {
                eprintln!("read {}: {}", args[1], e);
                std::process::exit(2);
            }
        }
    }
    run_stdin();
}

fn main() {
    run_cli();
}
