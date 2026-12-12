// Cocoon MCP 原生模板（2026-12-12 主人定：gcc 编译 C 程序做 MCP，不联网拉包）。
//
// 【为什么内置模板而不是网盘下载】
//   主人要求 toolchain 目录自带 MCP 编译/发布手册 + 已编译二进制 + 源码模板。
//   模板作为 Dart 常量随 App 一起发布，工具链安装时写盘到
//     <toolchain>/mcp/  下，AI 读手册就能自己 gcc 编译出 MCP 服务。
//   gcc 来自自编 OS（Cocoon AI OS 预装），全程离线。
//
// 【协议】MCP stdio JSON-RPC 2.0（换行分隔的 JSON，一端一行）。
//   实现 initialize / notifications/initialized / tools/list / tools/call / ping。
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;

class CocoonMcpTemplate {
  CocoonMcpTemplate._();

  /// toolchain 下的 MCP 子目录名。
  static const String dirName = 'mcp';

  /// 手册文件名。
  static const String manualFileName = 'MCP编译与发布手册.md';

  /// 模板源码文件名。
  static const String sourceFileName = 'mcp_server_template.c';

  /// 模板编译出的二进制名（架构无关名，实际在 OS 里 gcc 编译）。
  static const String binaryFileName = 'mcp-server';

  /// 内置示例工具数（模板自带两个演示工具：echo / add）。
  static const String sampleToolNames = 'echo, add';

  /// MCP 编译与发布手册（写进 toolchain/mcp/MCP编译与发布手册.md）。
  static const String manual = '''# MCP 编译与发布手册（Cocoon AI OS 原生）

这里放**用 C 写的原生 MCP 服务**，用系统自带的 gcc 编译，离线、干净，
不需要 uvx / npx / 联网拉任何包。

## 目录
- \`mcp_server_template.c\`  —— 可编译的 MCP 服务源码模板（stdio JSON-RPC）
- \`mcp-server\`             —— 模板编译好的示例二进制（可直接跑）
- \`MCP编译与发布手册.md\`   —— 本文件

## 1. 编译（在终端里，OS 内执行）
\`\`\`sh
cd /toolchain/mcp
gcc -O2 -std=c11 -o my_mcp mcp_server_template.c
chmod +x my_mcp
./my_mcp          # 直接跑会等 stdin 输入（正常，MCP 是stdio服务）
\`\`\`

## 2. 改工具（给 AI 看）
源码里 \`handle_tools_list()\` 定义工具清单，\`handle_tools_call()\` 处理调用。
照着 \`echo\` / \`add\` 两个示例改：
1. 在 \`handle_tools_list\` 里加一个 \`{"name":"xxx","description":"...","inputSchema":{...}}\`
2. 在 \`handle_tools_call\` 里加 \`else if (strcmp(name, "xxx") == 0)\` 分支
3. 重新 gcc 编译

## 3. 接入到 App（让 AI 能调用）
编译好的二进制放到你的**会话工作区**（不是 toolchain），然后在对话里对 AI 说：
「把这个 MCP 接入：路径 <工作区>/my_mcp，transport=stdio」
AI 会调 \`mcp_add\` 工具把它注册进去，工具以 \`mcp__<id>__<工具名>\` 出现。

也可以从 MCP 市场安装——市场里的条目就是这个模板改的 C 源码，
安装 = 下载源码 → gcc 编译 → 注册，全程本地。

## 4. 发布到市场（AI 用 publish_mcp 工具）
写好的 C 源码 + 编译后端，对 AI 说：
「把这个 MCP 源码发布到市场：<源码路径>」
AI 调 \`publish_mcp\` 工具上传，别人装的时候同样是 gcc 本地编译。

## 协议要点（排错用）
- 一行一个 JSON，stdin 读、stdout 写；**stderr 只写日志**，别污染 stdout
- 握手：initialize → 回 capabilities/tools → notifications/initialized → tools/list
- 调用：tools/call \{name, arguments\} → 回 \{content:[{type:"text",text:"..."}]\}
- 工具输出必须是 JSON 字符串，不要额外 printf 调试信息到 stdout
''';

  /// 模板 C 源码（可直接 gcc 编译，实现最小 MCP stdio 服务）。
  static const String source = r'''/*
 * Cocoon AI MCP 服务模板（C11 / stdio JSON-RPC 2.0）
 * 编译: gcc -O2 -std=c11 -o mcp-server mcp_server_template.c
 * 协议: 一行一个 JSON；stdin 读请求，stdout 写响应；stderr 只打日志。
 *
 * 自带两个示例工具：
 *   echo  - 回显一段文本 {text: "..."}
 *   add   - 两个数相加 {a: 1, b: 2}
 *
 * 只依赖 libc（无 cJSON 等第三方库），极简 JSON 解析够本模板用。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

static void logmsg(const char *s) {
    fprintf(stderr, "[mcp] %s\n", s);
}

/* 找 JSON 字符串字段的值（够模板用：形如 "key":"value"） */
static int json_str(const char *json, const char *key, char *out, size_t cap) {
    char pat[128];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = strstr(json, pat);
    if (!p) return 0;
    p = strchr(p, ':');
    if (!p) return 0;
    p++;
    while (*p && isspace((unsigned char)*p)) p++;
    if (*p != '"') return 0;
    p++;
    size_t n = 0;
    while (*p && *p != '"' && n + 1 < cap) {
        if (*p == '\\' && *(p + 1)) { p++; }
        out[n++] = *p++;
    }
    out[n] = 0;
    return 1;
}

/* 找 JSON 数字字段（形如 "a":1） */
static int json_num(const char *json, const char *key, double *out) {
    char pat[128];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = strstr(json, pat);
    if (!p) return 0;
    p = strchr(p, ':');
    if (!p) return 0;
    p++;
    *out = strtod(p, NULL);
    return 1;
}

static void send_raw(const char *s) {
    printf("%s\n", s);
    fflush(stdout);
}

/* tools/list：返回工具清单 */
static void handle_tools_list(int id) {
    const char *tools =
        "[{\"name\":\"echo\",\"description\":\"回显文本\","
        "\"inputSchema\":{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}},"
        "\"required\":[\"text\"]}},"
        "{\"name\":\"add\",\"description\":\"两个数相加\","
        "\"inputSchema\":{\"type\":\"object\",\"properties\":{\"a\":{\"type\":\"number\"},"
        "\"b\":{\"type\":\"number\"}},\"required\":[\"a\",\"b\"]}}]";
    char buf[8192];
    snprintf(buf, sizeof(buf),
             "{\"jsonrpc\":\"2.0\",\"id\":%d,\"result\":{\"tools\":%s}}", id, tools);
    send_raw(buf);
}

/* tools/call：执行工具，结果写成 JSON 文本 */
static void handle_tools_call(int id, const char *json) {
    char name[128] = {0};
    json_str(json, "name", name, sizeof(name));
    char text[4096] = {0};

    if (strcmp(name, "echo") == 0) {
        char v[2048] = {0};
        json_str(json, "text", v, sizeof(v));
        snprintf(text, sizeof(text), "{\"text\":\"%s\"}", v);
    } else if (strcmp(name, "add") == 0) {
        double a = 0, b = 0;
        json_num(json, "a", &a);
        json_num(json, "b", &b);
        snprintf(text, sizeof(text), "{\"result\":%.6g}", a + b);
    } else {
        snprintf(text, sizeof(text), "{\"error\":\"unknown tool: %s\"}", name);
    }

    /* content.text 必须是合法 JSON 字符串——这里做的是极简转义 */
    char escaped[8192];
    size_t n = 0;
    for (const char *p = text; *p && n + 2 < sizeof(escaped); p++) {
        if (*p == '"' || *p == '\\') escaped[n++] = '\\';
        escaped[n++] = *p;
    }
    escaped[n] = 0;

    char buf[16384];
    snprintf(buf, sizeof(buf),
             "{\"jsonrpc\":\"2.0\",\"id\":%d,\"result\":{\"content\":"
             "[{\"type\":\"text\",\"text\":\"%s\"}]}}", id, escaped);
    send_raw(buf);
}

int main(void) {
    char line[65536];
    logmsg("Cocoon MCP server ready (stdio)");
    while (fgets(line, sizeof(line), stdin)) {
        if (strstr(line, "\"method\":\"initialize\"") ||
            strstr(line, "\"method\": \"initialize\"")) {
            int id = 1;
            const char *p = strstr(line, "\"id\"");
            if (p) id = atoi(strchr(p, ':') + 1);
            char buf[1024];
            snprintf(buf, sizeof(buf),
                     "{\"jsonrpc\":\"2.0\",\"id\":%d,\"result\":"
                     "{\"protocolVersion\":\"2024-11-05\","
                     "\"capabilities\":{\"tools\":{}},"
                     "\"serverInfo\":{\"name\":\"cocoon-c-mcp\",\"version\":\"1.0\"}}}", id);
            send_raw(buf);
        } else if (strstr(line, "\"method\":\"tools/list\"") ||
                   strstr(line, "\"method\": \"tools/list\"")) {
            int id = 1;
            const char *p = strstr(line, "\"id\"");
            if (p) id = atoi(strchr(p, ':') + 1);
            handle_tools_list(id);
        } else if (strstr(line, "\"method\":\"tools/call\"") ||
                   strstr(line, "\"method\": \"tools/call\"")) {
            int id = 1;
            const char *p = strstr(line, "\"id\"");
            if (p) id = atoi(strchr(p, ':') + 1);
            handle_tools_call(id, line);
        } else if (strstr(line, "\"method\":\"ping\"") ||
                   strstr(line, "\"method\": \"ping\"")) {
            int id = 1;
            const char *p = strstr(line, "\"id\"");
            if (p) id = atoi(strchr(p, ':') + 1);
            char buf[256];
            snprintf(buf, sizeof(buf), "{\"jsonrpc\":\"2.0\",\"id\":%d,\"result\":{}}", id);
            send_raw(buf);
        }
        /* notifications/initialized 等无 id 通知：不回包 */
    }
    return 0;
}
''';

  /// 把手册 + 源码模板 + 已编译 arm64 二进制写到 <toolchainDir>/mcp/（幂等）。
  /// 源码用内置 Dart 常量（随 App 发布），二进制从 assets/mcp/mcp-server
  /// 复制（arm64 静态链接，OS 内直接可执行；非 arm64 平台则只放源码让 gcc 现场编）。
  static Future<void> deploy(String toolchainDir) async {
    try {
      final dir = Directory('$toolchainDir/$dirName');
      if (!await dir.exists()) await dir.create(recursive: true);
      await File('${dir.path}/$manualFileName').writeAsString(manual);
      await File('${dir.path}/$sourceFileName').writeAsString(source);
      // 已编译 arm64 二进制（静态链接，Cocoon AI OS arm64 直接跑）。
      try {
        final bytes = await rootBundle.load('assets/mcp/mcp-server');
        final bin = File('${dir.path}/$binaryFileName');
        await bin.writeAsBytes(bytes.buffer.asUint8List());
        // sdcardfs/工具链目录可能不支持 chmod，但静态二进制在 proot 里
        // 用绝对路径执行，权限不足时 gcc 现场编译兜底（手册第 1 节）。
        try {
          await Process.run('chmod', ['+x', bin.path]);
        } catch (_) {}
      } catch (_) {
        // 非 arm64 / assets 缺失：不影响，源码 + 手册仍在，gcc 现场编译。
      }
    } catch (_) {}
  }

  /// 是否已部署模板（判据：源码文件存在）。
  static bool isDeployed(String toolchainDir) =>
      File('$toolchainDir/$dirName/$sourceFileName').existsSync();
}