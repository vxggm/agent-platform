#![allow(non_snake_case, dead_code)]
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
