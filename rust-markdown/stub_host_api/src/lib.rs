#![allow(non_snake_case, dead_code)]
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
