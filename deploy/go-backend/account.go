package main

import (
	"crypto/tls"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"net/smtp"
	"regexp"
	"strings"
	"time"
)

var reUsername = regexp.MustCompile(`^[\p{Han}A-Za-z0-9_]{3,16}$`)
var reEmail = regexp.MustCompile(`^[^@\s]+@[^@\s]+\.[^@\s]+$`)

// parseDBTime 兼容两种格式：
//   1) parseTime=True 时 Scan 到 string 得到 RFC3339 "2026-12-17T14:45:13Z"
//   2) 旧格式 "2026-12-17 14:45:13"
// 解析失败返回零值，调用方需据此判定。
func parseDBTime(s string) (time.Time, error) {
	if t, err := time.Parse(time.RFC3339, s); err == nil {
		return t, nil
	}
	return time.Parse("2006-01-02 15:04:05", s)
}

func handleLogin(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, "仅支持 POST 请求", nil)
		return
	}
	b := reqBody(r)
	account := str(b["username"])
	password := str(b["password"])
	if account == "" || password == "" {
		writeJSON(w, 400, "用户名和密码不能为空", nil)
		return
	}
	var id, status, forumRole int
	var hash, uname, clientApp, banReason string
	var banUntil sql.NullTime
	err := db.QueryRow(`SELECT id,password,status,ban_until,IFNULL(ban_reason,''),username,IFNULL(client_app,'agent-workspace'),IFNULL(forum_role,0)
		FROM users WHERE username=? OR email=? LIMIT 1`, account, account).Scan(
		&id, &hash, &status, &banUntil, &banReason, &uname, &clientApp, &forumRole)
	if err == sql.ErrNoRows {
		writeJSON(w, 401, "用户名或密码错误", nil)
		return
	}
	if err != nil {
		writeJSON(w, 500, "数据库错误", nil)
		return
	}
	if status == 1 {
		if !banUntil.Valid {
			writeJSON(w, 403, "该账号已被永久封禁"+banSuffix(banReason), nil)
			return
		}
		if banUntil.Time.After(time.Now()) {
			hours := int(time.Until(banUntil.Time).Hours()) + 1
			writeJSON(w, 403, fmt.Sprintf("该账号已被封禁，剩余 %d 小时", hours)+banSuffix(banReason), nil)
			return
		}
		_, _ = db.Exec("UPDATE users SET status=0,ban_until=NULL,ban_reason='' WHERE id=?", id)
	}
	if !bcryptVerify(password, hash) {
		writeJSON(w, 401, "用户名或密码错误", nil)
		return
	}
	token := randToken()
	_, _ = db.Exec("UPDATE users SET token=?,token_expire=?,last_active=NOW() WHERE id=?", token, nowExpire(tokenTTLDays), id)
	writeJSON(w, 200, "登录成功", map[string]interface{}{
		"token": token, "username": uname, "client_app": clientApp,
	})
}

func handleRegister(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, "仅支持 POST 请求", nil)
		return
	}
	b := reqBody(r)
	username := str(b["username"])
	email := str(b["email"])
	code := str(b["code"])
	password := fmt.Sprint(b["password"])
	clientApp := str(b["client_app"])
	if clientApp == "" {
		clientApp = defaultApp
	}
	if username == "" || email == "" || code == "" || password == "" {
		writeJSON(w, 400, "参数不完整", nil)
		return
	}
	if !reUsername.MatchString(username) {
		writeJSON(w, 400, "用户名需为 3-16 位中文、字母、数字或下划线", nil)
		return
	}
	if !reEmail.MatchString(email) || len(email) > 254 {
		writeJSON(w, 400, "邮箱格式不正确", nil)
		return
	}
	if len(password) < 6 {
		writeJSON(w, 400, "密码至少 6 位", nil)
		return
	}
	// 查重
	var dupName string
	err := db.QueryRow("SELECT username FROM users WHERE username=? OR email=? LIMIT 1", username, email).Scan(&dupName)
	if err == nil {
		if dupName == username {
			writeJSON(w, 409, "用户名已被占用", nil)
		} else {
			writeJSON(w, 409, "该邮箱已注册，请直接登录", nil)
		}
		return
	}
	// 验证码（该邮箱最新一条）
	var codeID int
	var realCode, expireAt string
	err = db.QueryRow("SELECT id,code,expire_at FROM verify_codes WHERE email=? ORDER BY id DESC LIMIT 1", email).Scan(&codeID, &realCode, &expireAt)
	if err == sql.ErrNoRows {
		writeJSON(w, 400, "请先获取邮箱验证码", nil)
		return
	}
	exp, perr := parseDBTime(expireAt)
	if perr != nil || exp.Before(time.Now()) {
		writeJSON(w, 400, "验证码已过期，请重新发送", nil)
		return
	}
	if !strings.EqualFold(code, realCode) {
		writeJSON(w, 400, "验证码错误", nil)
		return
	}
	// 事务：删码 + 建用户 + 送体验金 + 发 token
	tx, err := db.Begin()
	if err != nil {
		writeJSON(w, 500, "注册失败", nil)
		return
	}
	defer tx.Rollback()
	if _, err = tx.Exec("DELETE FROM verify_codes WHERE id=?", codeID); err != nil {
		writeJSON(w, 500, "注册失败", nil)
		return
	}
	hash := bcryptHash(password)
	res, err := tx.Exec("INSERT INTO users (username,password,email,client_app,created_ip) VALUES (?,?,?,?,?)",
		username, hash, email, clientApp, clientIPv4(r))
	if err != nil {
		writeJSON(w, 500, "注册失败", map[string]interface{}{"detail": err.Error()})
		return
	}
	uid, _ := res.LastInsertId()
	_, _ = tx.Exec(`INSERT INTO kami_wallet (user_id,balance,total_redeemed,updated_at)
		VALUES (?,0.250000,0,NOW()) ON DUPLICATE KEY UPDATE updated_at=NOW()`, uid)
	token := randToken()
	_, _ = tx.Exec("UPDATE users SET token=?,token_expire=? WHERE id=?", token, nowExpire(tokenTTLDays), uid)
	if err = tx.Commit(); err != nil {
		writeJSON(w, 500, "注册失败", nil)
		return
	}
	writeJSON(w, 200, "注册成功", map[string]interface{}{"token": token, "username": username})
}

func handleLogout(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, "仅支持 POST 请求", nil)
		return
	}
	hdr := r.Header.Get("Authorization")
	if strings.HasPrefix(strings.ToLower(hdr), "bearer ") {
		token := strings.TrimSpace(hdr[7:])
		if token != "" {
			_, _ = db.Exec(`UPDATE users SET token='',token_expire=NULL WHERE token=?`, token)
		}
	}
	writeJSON(w, 200, "已退出登录", nil)
}

func handleMe(w http.ResponseWriter, r *http.Request) {
	u := requireUser(w, r, reqBody(r))
	if u == nil {
		return
	}
	var ci interface{}
	if u.ClientInfo.Valid && u.ClientInfo.String != "" {
		_ = json.Unmarshal([]byte(u.ClientInfo.String), &ci)
	}
	created := ""
	if len(u.CreatedAt) >= 19 {
		created = u.CreatedAt[:19]
	}
	writeJSON(w, 200, "成功", map[string]interface{}{
		"username": u.Username, "email": u.Email, "client_app": u.ClientApp,
		"created_at": created, "avatar": u.Avatar, "client_info": ci,
	})
}

func handleHeartbeat(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, "仅支持 POST 请求", nil)
		return
	}
	u := requireUser(w, r, reqBody(r))
	if u == nil {
		return
	}
	_, _ = db.Exec("UPDATE users SET last_active=NOW() WHERE id=?", u.ID)
	var c int
	_ = db.QueryRow("SELECT COUNT(*) FROM users WHERE last_active >= (NOW() - INTERVAL 24 HOUR)").Scan(&c)
	writeJSON(w, 200, "成功", map[string]interface{}{"active_count": c})
}

// sendMail 用 net/smtp 标准库发 163 邮箱（隐式 SSL 465）
func sendMail(to, subject, html, alt string) error {
	addr := fmt.Sprintf("%s:%d", smtpHost, smtpPort)
	msg := "From: " + smtpUser + "\r\n" +
		"To: " + to + "\r\n" +
		"Subject: " + subject + "\r\n" +
		"MIME-Version: 1.0\r\n" +
		"Content-Type: text/html; charset=UTF-8\r\n" +
		"\r\n" + html
	auth := smtp.PlainAuth("", smtpUser, smtpPass, smtpHost)
	// 163 用 465 隐式 SSL：直接 tls.Dial，不走 STARTTLS
	conn, err := tls.Dial("tcp", addr, &tls.Config{ServerName: smtpHost, MinVersion: tls.VersionTLS12})
	if err != nil {
		return err
	}
	c, err := smtp.NewClient(conn, smtpHost)
	if err != nil {
		conn.Close()
		return err
	}
	defer c.Close()
	if err = c.Auth(auth); err != nil {
		return err
	}
	if err = c.Mail(smtpUser); err != nil {
		return err
	}
	if err = c.Rcpt(to); err != nil {
		return err
	}
	wc, err := c.Data()
	if err != nil {
		return err
	}
	_, _ = wc.Write([]byte(msg))
	_ = wc.Close()
	return c.Quit()
}

func genCode() string {
	return fmt.Sprintf("%06d", time.Now().UnixNano()%1000000)
}

func saveCode(email string) (string, error) {
	code := genCode()
	_, err := db.Exec("INSERT INTO verify_codes (email,code,expire_at) VALUES (?,?,?)",
		email, code, time.Now().Add(time.Duration(codeTTL)*time.Second))
	return code, err
}

func handleSendCode(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, "仅支持 POST 请求", nil)
		return
	}
	email := str(reqBody(r)["email"])
	if email == "" || !reEmail.MatchString(email) || len(email) > 254 {
		writeJSON(w, 400, "邮箱格式不正确", nil)
		return
	}
	var dummy int
	err := db.QueryRow("SELECT id FROM users WHERE email=? LIMIT 1", email).Scan(&dummy)
	if err == nil {
		writeJSON(w, 409, "该邮箱已注册，请直接登录", nil)
		return
	}
	var created sql.NullTime
	err = db.QueryRow("SELECT created_at FROM verify_codes WHERE email=? ORDER BY id DESC LIMIT 1", email).Scan(&created)
	if err == nil && created.Valid && time.Since(created.Time) < time.Duration(codeCooldown)*time.Second {
		wait := int((time.Duration(codeCooldown)*time.Second - time.Since(created.Time)).Seconds()) + 1
		writeJSON(w, 429, fmt.Sprintf("发送太频繁，请 %d 秒后再试", wait), nil)
		return
	}
	code, err := saveCode(email)
	if err != nil {
		writeJSON(w, 500, "写入验证码失败，请稍后再试", nil)
		return
	}
	_, _ = db.Exec("DELETE FROM verify_codes WHERE expire_at < (NOW() - INTERVAL 1 DAY)")
	html := `<div style="max-width:420px;margin:0 auto;font-family:sans-serif">` +
		`<h2 style="color:#5267E8">` + appName + `</h2><p>你的注册验证码：</p>` +
		`<p style="font-size:28px;font-weight:bold;letter-spacing:6px;color:#10131A">` + code + `</p>` +
		`<p style="color:#7D8492;font-size:13px">验证码 10 分钟内有效。如果不是你本人操作，请忽略本邮件。</p></div>`
	if err = sendMail(email, appName+" 注册验证码", html, appName+" 注册验证码："+code); err != nil {
		writeJSON(w, 500, "邮件发送失败，请稍后再试", nil)
		return
	}
	writeJSON(w, 200, "验证码已发送，请查收邮箱", nil)
}

func handleResetPassword(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, "仅支持 POST 请求", nil)
		return
	}
	b := reqBody(r)
	action := str(b["action"])
	if action == "" {
		action = "send"
	}
	email := str(b["email"])
	if !reEmail.MatchString(email) {
		writeJSON(w, 400, "邮箱格式不正确", nil)
		return
	}
	if action == "send" {
		var dummy int
		err := db.QueryRow("SELECT id FROM users WHERE email=? LIMIT 1", email).Scan(&dummy)
		if err == sql.ErrNoRows {
			writeJSON(w, 404, "该邮箱未注册", nil)
			return
		}
		var created sql.NullTime
		err = db.QueryRow("SELECT created_at FROM verify_codes WHERE email=? ORDER BY id DESC LIMIT 1", email).Scan(&created)
		if err == nil && created.Valid && time.Since(created.Time) < time.Duration(codeCooldown)*time.Second {
			writeJSON(w, 429, "发送太频繁，请稍后再试", nil)
			return
		}
		code, err := saveCode(email)
		if err != nil {
			writeJSON(w, 500, "发送失败", nil)
			return
		}
		html := `<h2 style="color:#5267E8">` + appName + `</h2><p>你的密码重置验证码：</p>` +
			`<p style="font-size:28px;font-weight:bold;letter-spacing:6px">` + code + `</p><p>验证码 10 分钟内有效。</p>`
		if err = sendMail(email, appName+" 密码重置验证码", html, ""); err != nil {
			writeJSON(w, 500, "邮件发送失败，请稍后再试", nil)
			return
		}
		writeJSON(w, 200, "验证码已发送，请查收邮箱", nil)
		return
	}
	if action == "reset" {
		code := str(b["code"])
		password := fmt.Sprint(b["password"])
		if len(password) < 6 {
			writeJSON(w, 400, "密码至少 6 位", nil)
			return
		}
		var id int
		var realCode, expireAt string
		err := db.QueryRow("SELECT id,code,expire_at FROM verify_codes WHERE email=? ORDER BY id DESC LIMIT 1", email).Scan(&id, &realCode, &expireAt)
		exp, perr := parseDBTime(expireAt)
		if err != nil || perr != nil || exp.Before(time.Now()) || !strings.EqualFold(code, realCode) {
			writeJSON(w, 400, "验证码错误或已过期", nil)
			return
		}
		hash := bcryptHash(password)
		_, _ = db.Exec("UPDATE users SET password=?,token='',token_expire=NULL WHERE email=?", hash, email)
		_, _ = db.Exec("DELETE FROM verify_codes WHERE id=?", id)
		writeJSON(w, 200, "密码已重置，请重新登录", nil)
		return
	}
	writeJSON(w, 400, "未知操作", nil)
}