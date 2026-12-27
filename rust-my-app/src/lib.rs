//! my_app_sandbox —— 「我的应用」私有目录模拟的 Rust 核心（Android 专属，零外部依赖）。
//!
//! 【分工】
//!   Rust 负责 appId 净化、隔离目录树路径计算、目录创建与删除（快、低占用、纯原生）；
//!   Kotlin 只做必需的 Android Framework 接线（attachBaseContext 覆盖 getFilesDir 等）。
//!   桌面包不打进这个 .so。
//!
//! 【目录布局】
//!   <hostFilesDir>/my_apps/<safe_id>/
//!     files/             → getFilesDir()
//!     cache/             → getCacheDir()
//!     shared_prefs/      → getSharedPreferences()
//!     databases/         → getDatabasePath()
//!     app_<safe_id>/     → getDir(name)
//!
//! 【持久化】目录与内容跨重启保留；删除应用时才清理对应子树。

#![allow(non_snake_case)]

use std::ffi::{c_char, c_int, CStr, CString};
use std::fs;
use std::path::{Path, PathBuf};

/// 把任意 appId 净化为安全的目录名（只允许 [A-Za-z0-9_-]，最长 64 字节）。
fn sanitize_id(raw: &str) -> String {
    let mut out = String::with_capacity(16);
    for c in raw.chars() {
        if c.is_ascii_alphanumeric() || c == '_' || c == '-' {
            out.push(c);
            if out.len() >= 64 { break; }
        } else {
            out.push('_');
            if out.len() >= 64 { break; }
        }
    }
    if out.is_empty() { "default".to_string() } else { out }
}

/// 计算隔离根目录：<hostFilesDir>/my_apps/<safe_id>
fn root_for(host_files_dir: &str, app_id: &str) -> PathBuf {
    Path::new(host_files_dir).join("my_apps").join(sanitize_id(app_id))
}

/// 创建完整隔离目录树，返回根目录绝对路径。失败返回空 CString。
///
/// # Safety
/// host_files_dir 与 app_id 必须是以 NUL 结尾的合法 UTF-8 C 字符串。
#[no_mangle]
pub unsafe extern "C" fn myapp_prepare_dirs(
    host_files_dir: *const c_char,
    app_id: *const c_char,
) -> *mut c_char {
    if host_files_dir.is_null() || app_id.is_null() {
        return std::ptr::null_mut();
    }
    let base = match CStr::from_ptr(host_files_dir).to_str() {
        Ok(s) => s,
        Err(_) => return std::ptr::null_mut(),
    };
    let id = match CStr::from_ptr(app_id).to_str() {
        Ok(s) => s,
        Err(_) => return std::ptr::null_mut(),
    };
    let root = root_for(base, id);
    for sub in ["files", "cache", "shared_prefs", "databases"] {
        if fs::create_dir_all(root.join(sub)).is_err() {
            return std::ptr::null_mut();
        }
    }
    match CString::new(root.to_string_lossy().as_bytes()) {
        Ok(s) => s.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

/// 返回隔离目录内某个子路径的绝对路径（如 files/xxx）。失败返回空。
///
/// # Safety
/// 三个参数均为 NUL 结尾 UTF-8 C 字符串。
#[no_mangle]
pub unsafe extern "C" fn myapp_resolve_path(
    host_files_dir: *const c_char,
    app_id: *const c_char,
    relative: *const c_char,
) -> *mut c_char {
    if host_files_dir.is_null() || app_id.is_null() || relative.is_null() {
        return std::ptr::null_mut();
    }
    let base = match CStr::from_ptr(host_files_dir).to_str() { Ok(s) => s, Err(_) => return std::ptr::null_mut() };
    let id = match CStr::from_ptr(app_id).to_str() { Ok(s) => s, Err(_) => return std::ptr::null_mut() };
    let rel = match CStr::from_ptr(relative).to_str() { Ok(s) => s, Err(_) => return std::ptr::null_mut() };
    // 阻断路径穿越
    if rel.contains("..") || rel.starts_with('/') {
        return std::ptr::null_mut();
    }
    let full = root_for(base, id).join(rel);
    match CString::new(full.to_string_lossy().as_bytes()) {
        Ok(s) => s.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

/// 删除某个应用的隔离目录树（仅删除 my_apps/<safe_id>，不碰宿主其它数据）。
///
/// # Safety
/// 两个参数均为 NUL 结尾 UTF-8 C 字符串。
#[no_mangle]
pub unsafe extern "C" fn myapp_remove_dirs(
    host_files_dir: *const c_char,
    app_id: *const c_char,
) -> c_int {
    if host_files_dir.is_null() || app_id.is_null() { return 0; }
    let base = match CStr::from_ptr(host_files_dir).to_str() { Ok(s) => s, Err(_) => return 0 };
    let id = match CStr::from_ptr(app_id).to_str() { Ok(s) => s, Err(_) => return 0 };
    match fs::remove_dir_all(root_for(base, id)) {
        Ok(()) => 1,
        Err(_) => 0,
    }
}

/// 释放本库返回的 CString。
///
/// # Safety
/// ptr 必须是本库 myapp_* 函数返回的裸指针，且只释放一次。
#[no_mangle]
pub unsafe extern "C" fn myapp_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn sanitize() {
        assert_eq!(sanitize_id("myapp-123_abc"), "myapp-123_abc");
        assert_eq!(sanitize_id("../../evil"), "______evil");
        assert_eq!(sanitize_id(""), "default");
    }
}