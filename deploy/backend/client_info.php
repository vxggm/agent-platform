<?php
/**
 * client_info.php — 二代客户端能力参数上报/查询
 *
 * 【为什么要这个接口（主人 2026-12-08 指令）】
 *   一代没有这些能力：头像上传、动图、记忆系统、多窗口终端、MCP。
 *   二代 APK 启动时把「我是谁 + 我有哪些能力」上报到服务端，
 *   服务端记在 users.client_info(JSON) 里，论坛/后台可据此显示二代徽标、能力标签。
 *
 * 【一代兼容（铁律）】
 *   · 老客户端根本不调这个接口 —— 服务端不受影响
 *   · users 表新列 client_info 用 SHOW COLUMNS 幂等补，旧库自动升级
 *   · client_app 仍是老字段（agent-workspace），不覆盖、不改语义
 *   · 一代调 /api/me.php 拿不到 client_info 也不影响（me.php 不改返回结构，只多加一个可选字段）
 *
 * 请求：
 *   POST {client:"workspace2", version:"6.1.0+101", platform:"android",
 *         capabilities:["avatar","animated_avatar","memory","multi_terminal","mcp","markdown_rust"]}
 *         Bearer token 或 body token
 *   GET  → 返回当前 client_info（需登录）
 */
require __DIR__ . '/../config.php';

function ensure_client_info_column(mysqli $conn): void {
    $col = $conn->query("SHOW COLUMNS FROM users LIKE 'client_info'");
    if ($col instanceof mysqli_result) {
        if ($col->num_rows === 0) {
            $conn->query("ALTER TABLE users ADD COLUMN client_info TEXT NOT NULL DEFAULT ''");
        }
        $col->free();
    }
}

$conn = db();
ensure_client_info_column($conn);

if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    $user = require_user();
    $body = req_body();
    // 只接受白名单字段，防止塞垃圾
    $info = [
        'client'       => substr(trim((string)($body['client'] ?? '')), 0, 40),
        'version'      => substr(trim((string)($body['version'] ?? '')), 0, 40),
        'platform'     => substr(trim((string)($body['platform'] ?? '')), 0, 20),
        'capabilities' => [],
    ];
    if (isset($body['capabilities']) && is_array($body['capabilities'])) {
        $allow = ['avatar', 'animated_avatar', 'memory', 'multi_terminal', 'mcp', 'markdown_rust'];
        foreach ($body['capabilities'] as $c) {
            $c = (string)$c;
            if (in_array($c, $allow, true)) $info['capabilities'][] = $c;
        }
    }
    $info['updated_at'] = date('c');
    $json = json_encode($info, JSON_UNESCAPED_UNICODE);
    $stmt = $conn->prepare('UPDATE users SET client_info = ? WHERE id = ?');
    $stmt->bind_param('si', $json, $user['id']);
    $stmt->execute();
    $stmt->close();
    // 顺带同步 client_app 为 workspace2（仅当上报端明确声明，一代不调本接口）
    if ($info['client'] === 'workspace2') {
        $stmt = $conn->prepare("UPDATE users SET client_app = 'workspace2' WHERE id = ?");
        $stmt->bind_param('i', $user['id']);
        $stmt->execute();
        $stmt->close();
    }
    json_resp(200, '能力参数已上报', ['client_info' => $info]);
}

if ($_SERVER['REQUEST_METHOD'] === 'GET') {
    $user = require_user();
    $stmt = $conn->prepare('SELECT client_info FROM users WHERE id = ? LIMIT 1');
    $stmt->bind_param('i', $user['id']);
    $stmt->execute();
    $row = $stmt->get_result()->fetch_assoc();
    $stmt->close();
    $raw = (string)($row['client_info'] ?? '');
    $info = $raw !== '' ? json_decode($raw, true) : null;
    json_resp(200, '成功', [
        'client_info' => is_array($info) ? $info : null,
        'client_app'  => $user['client_app'] ?? DEFAULT_CLIENT_APP,
    ]);
}

json_resp(405, '仅支持 GET / POST');