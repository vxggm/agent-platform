//! markdown_parser —— 二代 Operit2 Markdown 解析器的 C ABI 封装。
//!
//! 解析逻辑 100% 来自 Operit2-2.0.0-preview.49 的 operit-util crate：
//!   MarkdownRenderStream.rs + stream/(全插件) + streamnative/ + ChatMarkupRegex.rs
//! 由 setup.py 自动复制并剥离测试模块，operation_host_api 用 stub 替代。
//! 这里只加一层 C ABI：把 MarkdownRenderEventStream::fromContent() 的事件流
//! 序列化成 JSON 字符串返回给 Dart。
#![allow(non_snake_case, dead_code, unused_imports)]

mod MarkdownRenderStream;
mod ChatMarkupRegex;
mod stream;
mod streamnative;

// 解析链里 `crate::AppLogger::AppLogger` → re-export 到 operit_host_api 的 stub
pub mod AppLogger {
    pub use operit_host_api::AppLogger::AppLogger;
    pub use operit_host_api::AppLogger::VERBOSE_LEVEL_1;
    pub use operit_host_api::AppLogger::VERBOSE_LEVEL_2;
    pub use operit_host_api::AppLogger::VERBOSE_LEVEL_3;
    pub use operit_host_api::AppLogger::VERBOSE_LEVEL_4;
    pub use operit_host_api::AppLogger::VERBOSE_LEVEL_5;
    pub use operit_host_api::AppLogger::VERBOSE_LEVEL_6;
}

use std::ffi::{c_char, c_int, CString};
use MarkdownRenderStream::{MarkdownRenderEventStream, MarkdownStreamEvent};

/// 把事件流序列化成 JSON（手写，零 serde_json 依赖，避免拖依赖链）。
fn events_to_json(events: &[MarkdownStreamEvent]) -> String {
    let mut parts = Vec::with_capacity(events.len());
    for e in events {
        let mut s = String::from("{");
        s.push_str(&format!("\"type\":{}", json_str(&e.eventType)));
        if let Some(v) = &e.value {
            s.push_str(&format!(",\"value\":{}", json_str(v)));
        }
        if let Some(v) = &e.id {
            s.push_str(&format!(",\"id\":{}", json_str(v)));
        }
        if let Some(v) = e.blockId {
            s.push_str(&format!(",\"blockId\":{}", v));
        }
        if let Some(v) = e.inlineId {
            s.push_str(&format!(",\"inlineId\":{}", v));
        }
        if let Some(v) = e.parentBlockId {
            s.push_str(&format!(",\"parentBlockId\":{}", v));
        }
        if let Some(v) = &e.nodeType {
            s.push_str(&format!(",\"nodeType\":{}", json_str(v)));
        }
        if let Some(v) = e.headerLevel {
            s.push_str(&format!(",\"headerLevel\":{}", v));
        }
        s.push('}');
        parts.push(s);
    }
    format!("[{}]", parts.join(","))
}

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

/// 解析 UTF-8 markdown 全文，返回 JSON 事件流字符串（调用方负责 markdown_free）。
///
/// # Safety
/// input_ptr 必须指向 len 字节的有效 UTF-8；len 是字节长度。
#[no_mangle]
pub unsafe extern "C" fn markdown_parse_json(
    input_ptr: *const u8,
    len: c_int,
) -> *mut c_char {
    if input_ptr.is_null() || len < 0 {
        return CString::new("[]").unwrap().into_raw();
    }
    let bytes = std::slice::from_raw_parts(input_ptr, len as usize);
    let text = String::from_utf8_lossy(bytes);
    // 二代真实入口：fromContent(content) → 事件流；finish() 收尾未闭合语法。
    let mut stream = MarkdownRenderEventStream::new(String::new());
    let mut events = stream.pushChunk(&text);
    events.extend(stream.finish());
    let json = events_to_json(&events);
    CString::new(json).unwrap_or_else(|_| CString::new("[]").unwrap()).into_raw()
}

/// 释放 markdown_parse_json 返回的字符串。
///
/// # Safety
/// ptr 必须是 markdown_parse_json 返回的指针，且只能释放一次。
#[no_mangle]
pub unsafe extern "C" fn markdown_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

/// 版本号（诊断用）。
#[no_mangle]
pub extern "C" fn markdown_version() -> c_int {
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_basic_markdown() {
        let src = "# 标题\n\n普通段落 **粗体** 和 `代码`\n\n```dart\nprint('hi');\n```\n";
        let mut stream = MarkdownRenderEventStream::new(String::new());
        let mut events = stream.pushChunk(src);
        events.extend(stream.finish());
        assert!(!events.is_empty(), "应该产出事件");
        let json = events_to_json(&events);
        assert!(json.contains("header") || json.contains("blockBegin"), "应有标题事件: {json}");
        assert!(json.contains("codeBlock") || json.contains("CodeBlock") || json.contains("code"), "应有代码块: {json}");
        println!("EVENTS_JSON={json}");
    }

    #[test]
    fn parse_table_and_inline() {
        let src = "| a | b |\n|---|---|\n| 1 | 2 |\n\n有 [链接](https://x.com) 和 ~~删除~~。\n";
        let mut stream = MarkdownRenderEventStream::new(String::new());
        let mut events = stream.pushChunk(src);
        events.extend(stream.finish());
        let json = events_to_json(&events);
        assert!(json.contains("table") || json.contains("Table"), "应有表格: {json}");
        println!("TABLE_JSON={json}");
    }
}