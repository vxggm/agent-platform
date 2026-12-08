<?php
/**
 * avatar_upload.php — 用户头像上传（支持静态图 + 动图）
 *
 * 【二代新增，一代服务端不受影响】
 *   请求：POST multipart/form-data，字段 avatar，Bearer token 或 body token
 *   允许：image/jpeg image/png image/gif image/webp（gif/webp 为动图，原样保存不转码）
 *   上限：5MB
 *   落盘：/var/www/agent-backend/api/uploads/avatars/<user_id>.<ext>
 *   返回：{"code":200,"data":{"avatar":"/api/uploads/avatars/<id>.<ext>"}}
 *
 * 【动图关键】绝不重采样/转码。GIF 动画帧、WebP 动画全部原样 move_uploaded_file，
 *   Flutter Image.network 原生逐帧播放。
 */
require __DIR__ . '/../config.php';
$user = require_user();

if ($_SERVER['REQUEST_METHOD'] !== 'POST') json_resp(405, '仅支持 POST');
if (!isset($_FILES['avatar']) || !is_array($_FILES['avatar'])) {
    json_resp(400, '缺少 avatar 文件字段');
}
$f = $_FILES['avatar'];
if ($f['error'] !== UPLOAD_ERR_OK) json_resp(400, '上传失败，错误码 ' . $f['error']);
if ($f['size'] <= 0 || $f['size'] > 5 * 1048576) json_resp(400, '头像大小需在 5MB 以内');

// 用 finfo 读真实 MIME（不信客户端给的 type），防伪装
$finfo = new finfo(FILEINFO_MIME_TYPE);
$mime = (string)$finfo->file($f['tmp_name']);
$extByMime = [
    'image/jpeg' => 'jpg',
    'image/png'  => 'png',
    'image/gif'  => 'gif',   // 动图
    'image/webp' => 'webp',  // 动图
];
if (!isset($extByMime[$mime])) {
    json_resp(400, '仅支持 JPG / PNG / GIF / WebP 图片');
}
$ext = $extByMime[$mime];

// 二次校验：确认是真图片（getimagesize 对 gif/webp 同样有效，不解码动画帧）
$info = @getimagesize($f['tmp_name']);
if ($info === false) json_resp(400, '文件内容不是有效图片');

// 落盘目录（按 user_id 命名，覆盖旧头像）
$dir = __DIR__ . '/uploads/avatars';
if (!is_dir($dir) && !mkdir($dir, 0755, true) && !is_dir($dir)) {
    json_resp(500, '无法创建头像目录');
}
$uid = (int)$user['id'];
$fname = $uid . '.' . $ext;
// 先清掉该用户旧头像（各种扩展名），避免换格式后残留
foreach (glob($dir . '/' . $uid . '.*') as $old) {
    if (is_file($old)) @unlink($old);
}
if (!move_uploaded_file($f['tmp_name'], $dir . '/' . $fname)) {
    json_resp(500, '保存头像失败');
}
@chmod($dir . '/' . $fname, 0644);

$rel = '/api/uploads/avatars/' . $fname;
// users 表补 avatar 列（幂等，兼容旧库）
$conn = db();
$col = $conn->query("SHOW COLUMNS FROM users LIKE 'avatar'");
if ($col instanceof mysqli_result) {
    if ($col->num_rows === 0) {
        $conn->query("ALTER TABLE users ADD COLUMN avatar VARCHAR(255) NOT NULL DEFAULT ''");
    }
    $col->free();
}
$stmt = $conn->prepare('UPDATE users SET avatar = ? WHERE id = ?');
$stmt->bind_param('si', $rel, $uid);
$stmt->execute();
$stmt->close();

json_resp(200, '头像已更新', ['avatar' => $rel]);
