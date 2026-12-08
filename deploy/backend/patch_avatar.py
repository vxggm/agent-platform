import io

# 1) me.php 加 avatar + client_info 字段（保留原字段，只追加）
p = "/var/www/agent-backend/api/me.php"
s = io.open(p, encoding="utf-8").read()
needle = "    'created_at' => $user['created_at'],\n"
add = (
    "    'created_at' => $user['created_at'],\n"
    "    'avatar' => $user['avatar'] ?? '',\n"
    "    'client_info' => !empty($user['client_info']) ? json_decode($user['client_info'], true) : null,\n"
)
if "'avatar'" not in s and needle in s:
    s = s.replace(needle, add, 1)
    io.open(p, "w", encoding="utf-8").write(s)
    print("me.php patched")
elif "'avatar'" in s:
    print("me.php already")
else:
    print("me.php NEEDLE NOT FOUND")

# 2) require_user 的 SELECT 补 avatar + client_info 列（me.php 要用）
p = "/var/www/agent-backend/config.php"
s = io.open(p, encoding="utf-8").read()
old = ", forum_role FROM users WHERE token = ? LIMIT 1"
new = ", forum_role, avatar, client_info FROM users WHERE token = ? LIMIT 1"
if old in s:
    s = s.replace(old, new, 1)
    io.open(p, "w", encoding="utf-8").write(s)
    print("config.php SELECT patched")
else:
    print("config.php SELECT already/not found")

# 3) forum_list.php 三处 JOIN users 查询加 u.avatar AS author_avatar
p = "/var/www/agent-backend/api/forum_list.php"
s = io.open(p, encoding="utf-8").read()
n = s.count("u.client_app AS author_app")
s = s.replace("u.client_app AS author_app", "u.client_app AS author_app, u.avatar AS author_avatar")
io.open(p, "w", encoding="utf-8").write(s)
print("forum_list.php replaced", n, "spots")
