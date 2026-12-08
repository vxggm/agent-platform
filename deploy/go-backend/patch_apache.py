import io, shutil, time

conf = "/etc/apache2/sites-enabled/ddns-api-80-le-ssl.conf"
bak = conf + ".bak-go-" + time.strftime("%Y%m%d%H%M%S")
shutil.copy2(conf, bak)
s = io.open(conf, encoding="utf-8").read()

if "agentapi 8091" in s:
    print("ALREADY PATCHED")
else:
    # 要 Go 化的接口（deploy_* 保留 PHP）
    api_paths = [
        "login.php", "register.php", "logout.php", "me.php", "heartbeat.php",
        "send_code.php", "reset_password.php",
        "avatar_upload.php", "client_info.php",
        "forum_list.php", "forum_action.php", "forum_download.php",
        "market_list.php", "market_submit.php", "market_manage.php", "market_download.php",
    ]
    lines = ["  # ===== agentapi 8091 (Go, replaces mod_php) 2026-12-08 ====="]
    for p in api_paths:
        lines.append("  ProxyPass /api/%s http://127.0.0.1:8091/api/%s" % (p, p))
        lines.append("  ProxyPassReverse /api/%s http://127.0.0.1:8091/api/%s" % (p, p))
    # 上传文件静态托管（头像/附件/市场包）——走 Go FileServer 统一
    lines.append("  ProxyPass /api/uploads/ http://127.0.0.1:8091/api/uploads/")
    lines.append("  ProxyPassReverse /api/uploads/ http://127.0.0.1:8091/api/uploads/")
    block = "\n".join(lines) + "\n"

    # 插到 </VirtualHost> 前
    idx = s.rfind("</VirtualHost>")
    if idx < 0:
        print("NO VirtualHost FOUND")
    else:
        s = s[:idx] + block + s[idx:]
        io.open(conf, "w", encoding="utf-8").write(s)
        print("PATCHED", bak, "->", len(api_paths), "apis + uploads")