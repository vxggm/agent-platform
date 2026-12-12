/*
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
