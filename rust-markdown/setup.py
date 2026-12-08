#!/usr/bin/env python3
"""从 Operit2 preview.49 源码自动搭建自包含 markdown_parser crate。

做的事：
1) 复制解析链所需 .rs 到 src/（保持原相对路径 crate::stream / crate::streamnative）
2) 剥掉每个文件的 #[cfg(test)] mod tests {...}（避免引入 dev 依赖）
3) 生成 operit_host_api stub crate（只提供解析链用到的 AtomicU64 / TimeUtils / log 函数）
4) 生成 lib.rs（按原 lib.rs 的 mod 声明 + C ABI 导出）
5) 生成 Cargo.toml（依赖 serde/serde_json/tokio + stub）

源路径固定为工作区 reference/Operit2-2.0.0-preview.49。
"""
import io
import os
import re

ROOT = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.normpath(os.path.join(
    ROOT, "..", "reference", "Operit2-2.0.0-preview.49",
    "core", "crates", "foundation", "util", "src"))
STUB = os.path.join(ROOT, "stub_host_api")

# 需要复制的文件（解析链依赖闭包，不含测试）
FILES = [
    "MarkdownRenderStream.rs",
    "ChatMarkupRegex.rs",
    "stream/mod.rs",
    "stream/Stream.rs",
    "stream/StreamBuilders.rs",
    "stream/StreamGroup.rs",
    "stream/StreamKmpGraph.rs",
    "stream/StreamKmpMatchResult.rs",
    "stream/StreamOperators.rs",
    "stream/StringExtensions.rs",
    "stream/HotStream.rs",
    "stream/ReverseStream.rs",
    "stream/RevisableTextStream.rs",
    "stream/TextStreamRevisionTracker.rs",
    "stream/plugins/mod.rs",
    "stream/plugins/StreamPlugin.rs",
    "stream/plugins/StreamMarkdownPlugin.rs",
    "stream/plugins/StreamXmlPlugin.rs",
    "stream/plugins/BaseJsonPlugin.rs",
    "stream/plugins/StreamJsonPlugin.rs",
    "stream/plugins/StreamPureJsonPlugin.rs",
    "streamnative/mod.rs",
    "streamnative/MarkdownInlineStream.rs",
    "streamnative/NativeMarkdownSplitter.rs",
    "streamnative/NativeMarkdownStreamOperators.rs",
    "streamnative/NativeXmlSplitter.rs",
]

# 剥掉 #[cfg(test)] mod tests { ... }：用括号计数，找到匹配的 }。
def strip_tests(s: str) -> str:
    """只剥掉 `#[cfg(test)] mod tests { ... }` 整个模块。

    ⚠ 关键：`#[cfg(test)]` 也可能出现在 struct 字段 / impl 语句前
    （如 #[cfg(test)] pub processed_chars: usize），那些必须原样保留，
    否则会把结构体的闭合括号一起吃掉（run 实测踩过：MarkdownInlineStream
    被剥成 unclosed delimiter）。这种行内 cfg 编译期会自动剔除，不用管。
    """
    out = []
    lines = s.split("\n")
    i = 0
    while i < len(lines):
        line = lines[i]
        # 只在 #[cfg(test)] 的【下一非空行】就是 mod tests 时，才剥整个模块
        if re.match(r'\s*#\[cfg\(test\)\]\s*$', line):
            j = i + 1
            while j < len(lines) and lines[j].strip() == "":
                j += 1
            if j < len(lines) and re.match(r'\s*(pub\s+)?mod\s+tests\s*\{', lines[j]):
                depth = 0
                started = False
                k = j
                while k < len(lines):
                    depth += lines[k].count("{") - lines[k].count("}")
                    if "{" in lines[k]:
                        started = True
                    if started and depth <= 0:
                        break
                    k += 1
                i = k + 1  # 跳过整个 tests 模块
                continue
        out.append(line)
        i += 1
    return "\n".join(out)

def main():
    os.makedirs(os.path.join(ROOT, "src"), exist_ok=True)
    os.makedirs(os.path.join(STUB, "src"), exist_ok=True)

    for f in FILES:
        src = os.path.join(SRC, f)
        dst = os.path.join(ROOT, "src", f)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        if not os.path.exists(src):
            print("MISSING SOURCE:", f)
            continue
        s = io.open(src, encoding="utf-8").read()
        s = strip_tests(s)
        # 剥掉 MarkdownRenderStream 里的 #[cfg(test)] use 残留
        io.open(dst, "w", encoding="utf-8").write(s)
        print("copied", f, len(s), "B")

    # AppLogger stub（解析链只用到 trace/v_with_level/w/e）
    app_logger = '''#![allow(non_snake_case, dead_code)]
use std::sync::OnceLock;
static LOG: OnceLock<Vec<String>> = OnceLock::new();
pub const VERBOSE_LEVEL_6: usize = 6;
pub struct AppLogger;
impl AppLogger {
    pub fn trace(_t: &str, m: &str) { Self::push("T", m); }
    pub fn v_with_level(level: usize, _t: &str, m: &str) { Self::push(&format!("V{}", level), m); }
    pub fn w(_t: &str, m: &str) { Self::push("W", m); }
    pub fn e(_t: &str, m: &str) { Self::push("E", m); }
    fn push(_lv: &str, _m: &str) { /* no-op: 解析器无需日志 */ }
}
'''
    io.open(os.path.join(STUB, "src", "AppLogger.rs"), "w", encoding="utf-8").write(app_logger)

    # operit_host_api stub crate
    host_api = '''#![allow(non_snake_case, dead_code)]
pub mod AtomicCounter {
    #[cfg(target_has_atomic = "64")]
    pub use std::sync::atomic::AtomicU64;
}
pub mod AppLogger { pub use crate::app_logger_stub::AppLogger; }
pub mod TimeUtils {
    pub fn currentTimeMillisU128() -> u128 {
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis()).unwrap_or(0)
    }
}
pub mod app_logger_stub {
    include!("app_logger_body.rs");
}
'''
    # 直接把 AppLogger 内容内联进来更简单
    host_api = '''#![allow(non_snake_case, dead_code)]
//! operit-host-api 最小 stub —— 只提供 Markdown 解析链编译所需符号。
pub mod AtomicCounter {
    #[cfg(target_has_atomic = "64")]
    pub use std::sync::atomic::AtomicU64;
    #[cfg(not(target_has_atomic = "64"))]
    pub type AtomicU64 = std::sync::Mutex<u64>;
}
pub mod TimeUtils {
    pub fn currentTimeMillisU128() -> u128 {
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis()).unwrap_or(0)
    }
}
pub mod AppLogger {
    pub const VERBOSE_LEVEL_1: i32 = 1;
    pub const VERBOSE_LEVEL_2: i32 = 2;
    pub const VERBOSE_LEVEL_3: i32 = 3;
    pub const VERBOSE_LEVEL_4: i32 = 4;
    pub const VERBOSE_LEVEL_5: i32 = 5;
    pub const VERBOSE_LEVEL_6: i32 = 6;
    pub struct AppLogger;
    impl AppLogger {
        pub fn v(_t: &str, _m: &str) -> i32 { 0 }
        pub fn v_with_level(_t: &str, _m: &str, _l: i32) -> i32 { 0 }
        pub fn trace(_t: &str, _m: &str) -> i32 { 0 }
        pub fn trace_detail(_t: &str, _m: &str) -> i32 { 0 }
        pub fn w(_t: &str, _m: &str) -> i32 { 0 }
        pub fn e(_t: &str, _m: &str) -> i32 { 0 }
        pub fn i(_t: &str, _m: &str) -> i32 { 0 }
        pub fn d(_t: &str, _m: &str) -> i32 { 0 }
        pub fn println(_p: i32, _t: &str, _m: &str) -> i32 { 0 }
    }
}
/// HotStream 用它拿任务调度器；解析器同步执行，给个直调兜底。
pub mod HostManager {
    use std::future::Future;
    use std::pin::Pin;
    // 真实 host 的 collect future 不是 Send（Pin<Box<dyn Future>>），stub 必须匹配。
    type AsyncTask = Box<dyn FnOnce() -> Pin<Box<dyn Future<Output = ()>>>>;
    pub trait HostRuntimeTaskSchedulerHost {
        fn spawn_task(&self, task: Box<dyn FnOnce() + Send + 'static>);
        fn scheduleHostRuntimeAsyncTask(&self, _name: &str, task: AsyncTask) -> Result<(), String> {
            let _fut = task(); // 解析器同步路径不跑异步任务，构造后即弃
            Ok(())
        }
        fn scheduleDelayedHostRuntimeTask(
            &self, _name: &str, _delay_ms: u64, task: Box<dyn FnOnce() + Send>) -> Result<(), String> {
            task();
            Ok(())
        }
    }
    struct InlineScheduler;
    impl HostRuntimeTaskSchedulerHost for InlineScheduler {
        fn spawn_task(&self, task: Box<dyn FnOnce() + Send + 'static>) { task(); }
    }
    pub fn defaultHostRuntimeTaskSchedulerHost()
        -> std::sync::Arc<dyn HostRuntimeTaskSchedulerHost + Send + Sync>
    { std::sync::Arc::new(InlineScheduler) }
    pub fn setDefaultHostRuntimeTaskSchedulerHost(
        _host: std::sync::Arc<dyn HostRuntimeTaskSchedulerHost + Send + Sync>) {}
}
pub use AtomicCounter::AtomicU64;
'''
    io.open(os.path.join(STUB, "src", "lib.rs"), "w", encoding="utf-8").write(host_api)
    stub_toml = '''[package]
name = "operit-host-api"
version = "0.1.0"
edition = "2021"
'''
    io.open(os.path.join(STUB, "Cargo.toml"), "w", encoding="utf-8").write(stub_toml)

    print("STUB created at", STUB)

if __name__ == "__main__":
    main()