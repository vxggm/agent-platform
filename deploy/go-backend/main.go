// agentapi — Agent Workspace 后端 API（Go 单体，替代 mod_php）。
//
// 【为什么 Go 化（主人 2026-12-08 指令）】
//   服务器内存 956MB，mod_php 每个请求 fork 一个 php-fpm worker + php 模块常驻，
//   forum_list 这类接口还因 /tmp tmpfs 满反复 500。Go 单进程常驻，内存占用稳定几十 MB。
//
// 【兼容铁律】
//   · 响应体格式与 PHP 完全一致：{"code":200,"msg":"...","data":{...}}
//   · 账号/论坛/市场接口路径、参数、字段名逐字照抄 PHP 原版（见 php_dump*.txt）
//   · 一代老客户端照常调用，零改动；二代新增接口（头像/client_info）也在这
//   · deploy_* 系列依赖 root helper + 从机 SSH，暂留 PHP 反代（低频高风险）
//
// 【部署】Apache ProxyPass /api/<高频接口> → http://127.0.0.1:8091/
package main

import (
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	_ "github.com/go-sql-driver/mysql"
	"golang.org/x/crypto/bcrypt"
)

const (
	dbDSN        = "agent:Ag3nt_Db_2026!x@tcp(127.0.0.1:3306)/agent?charset=utf8mb4&parseTime=True&loc=Local"
	defaultApp   = "agent-workspace"
	tokenTTLDays = 30
	codeTTL      = 600
	codeCooldown = 60
	smtpHost     = "smtp.163.com"
	smtpPort     = 465
	smtpUser     = "nb6661145145666nb@163.com"
	smtpPass     = "KAvHufxdDKFGzjVe"
	senderName   = "Agent Workspace"
	appName      = "Agent Workspace"
	uploadRoot   = "/var/www/agent-backend/api/uploads"
)

var db *sql.DB

func main() {
	var err error
	db, err = sql.Open("mysql", dbDSN)
	if err != nil {
		log.Fatal("db open:", err)
	}
	db.SetMaxOpenConns(8)
	db.SetMaxIdleConns(4)
	if err = db.Ping(); err != nil {
		log.Fatal("db ping:", err)
	}
	ensureSchema()
	ensureUpdateSchema()
	ensureWorkflowSchema()

	mux := http.NewServeMux()
	// ---- 账号 ----
	mux.HandleFunc("/api/login.php", handleLogin)
	mux.HandleFunc("/api/register.php", handleRegister)
	mux.HandleFunc("/api/logout.php", handleLogout)
	mux.HandleFunc("/api/me.php", handleMe)
	mux.HandleFunc("/api/heartbeat.php", handleHeartbeat)
	mux.HandleFunc("/api/send_code.php", handleSendCode)
	mux.HandleFunc("/api/reset_password.php", handleResetPassword)
	// ---- 二代新增 ----
	mux.HandleFunc("/api/avatar_upload.php", handleAvatarUpload)
	mux.HandleFunc("/api/client_info.php", handleClientInfo)
	// ---- 论坛 ----
	mux.HandleFunc("/api/forum_list.php", handleForumList)
	mux.HandleFunc("/api/forum_action.php", handleForumAction)
	mux.HandleFunc("/api/forum_download.php", handleForumDownload)
	// ---- 市场 ----
	mux.HandleFunc("/api/market_list.php", handleMarketList)
	mux.HandleFunc("/api/market_submit.php", handleMarketSubmit)
	mux.HandleFunc("/api/market_manage.php", handleMarketManage)
	mux.HandleFunc("/api/market_download.php", handleMarketDownload)
	// ---- 版本检测 / 更新公告（2026-12-19 二代 2.0）----
	mux.HandleFunc("/api/app_update.php", handleAppUpdate)
	mux.HandleFunc("/api/app_notice.php", handleAppNotice)
	// ---- APK 端公共工作流工具（2026-12-26）----
	mux.HandleFunc("/api/wf_info.php", handleWfInfo)
	mux.HandleFunc("/api/wf_repo.php", handleWfRepo)
	mux.HandleFunc("/api/wf_branch.php", handleWfBranch)
	mux.HandleFunc("/api/wf_upload.php", handleWfUpload)
	mux.HandleFunc("/api/wf_files.php", handleWfFiles)
	mux.HandleFunc("/api/wf_commits.php", handleWfCommits)
	mux.HandleFunc("/api/wf_snapshot.php", handleWfSnapshot)
	mux.HandleFunc("/api/wf_workflow.php", handleWfWorkflow)
	// ---- 静态上传文件（头像 / 论坛附件 / 市场包）----
	mux.Handle("/api/uploads/", http.StripPrefix("/api/", http.FileServer(http.Dir("/var/www/agent-backend/api"))))

	addr := "127.0.0.1:8091"
	log.Printf("agentapi listening on %s", addr)
	srv := &http.Server{
		Addr:              addr,
		Handler:           recoverWrap(logWrap(mux)),
		ReadHeaderTimeout: 10 * time.Second,
	}
	log.Fatal(srv.ListenAndServe())
}

// ---------------- 基础设施 ----------------

type resp struct {
	Code int         `json:"code"`
	Msg  string      `json:"msg"`
	Data interface{} `json:"data,omitempty"`
}

func writeJSON(w http.ResponseWriter, code int, msg string, data interface{}) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Access-Control-Allow-Origin", "*")
	w.Header().Set("Access-Control-Allow-Headers", "Content-Type, Authorization")
	w.Header().Set("Access-Control-Allow-Methods", "POST, GET, OPTIONS")
	w.WriteHeader(http.StatusOK) // 业务错误一律 HTTP 200 + body.code（与 PHP 一致）
	_ = json.NewEncoder(w).Encode(resp{code, msg, data})
}

func recoverWrap(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if e := recover(); e != nil {
				log.Printf("PANIC %s: %v", r.URL.Path, e)
				writeJSON(w, 500, "服务器内部错误", nil)
			}
		}()
		next.ServeHTTP(w, r)
	})
}

func logWrap(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		next.ServeHTTP(w, r)
		log.Printf("%s %s %s", r.Method, r.URL.Path, time.Since(start).Round(time.Millisecond))
	})
}

func reqBody(r *http.Request) map[string]interface{} {
	m := map[string]interface{}{}
	ct := r.Header.Get("Content-Type")
	if strings.Contains(ct, "application/json") {
		var v interface{}
		if json.NewDecoder(r.Body).Decode(&v) == nil {
			if mm, ok := v.(map[string]interface{}); ok {
				return mm
			}
		}
	}
	_ = r.ParseForm()
	for k, vs := range r.PostForm {
		if len(vs) > 0 {
			m[k] = vs[0]
		}
	}
	for k, vs := range r.URL.Query() {
		if len(vs) > 0 {
			if _, exists := m[k]; !exists {
				m[k] = vs[0]
			}
		}
	}
	return m
}

func str(v interface{}) string {
	if v == nil {
		return ""
	}
	return strings.TrimSpace(fmt.Sprint(v))
}

func intv(v interface{}) int {
	switch x := v.(type) {
	case int:
		return x
	case int64:
		return int(x)
	case float64:
		return int(x)
	case json.Number:
		i, _ := strconv.Atoi(string(x))
		return i
	}
	i, _ := strconv.Atoi(str(v))
	return i
}

func randToken() string {
	b := make([]byte, 32)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func nowExpire(days int) time.Time {
	return time.Now().AddDate(0, 0, days)
}

// User 登录用户行
type User struct {
	ID          int
	Username    string
	Email       string
	Password    string
	TokenExpire sql.NullTime
	Status      int
	BanUntil    sql.NullTime
	BanReason   string
	ClientApp   string
	CreatedAt   string
	ForumRole   int
	Avatar      string
	ClientInfo  sql.NullString
}

// requireUser 解析 Bearer 或 body token，校验过期/封禁。失败直接写响应并返回 nil。
func requireUser(w http.ResponseWriter, r *http.Request, body map[string]interface{}) *User {
	hdr := r.Header.Get("Authorization")
	token := ""
	if strings.HasPrefix(strings.ToLower(hdr), "bearer ") {
		token = strings.TrimSpace(hdr[7:])
	}
	if token == "" {
		token = str(body["token"])
	}
	if token == "" {
		writeJSON(w, 401, "未登录或 token 缺失", nil)
		return nil
	}
	u := queryUserByToken(token)
	if u == nil {
		writeJSON(w, 401, "token 无效，请重新登录", nil)
		return nil
	}
	if u.TokenExpire.Valid && u.TokenExpire.Time.Before(time.Now()) {
		writeJSON(w, 401, "登录已过期，请重新登录", nil)
		return nil
	}
	if u.Status == 1 {
		if !u.BanUntil.Valid {
			writeJSON(w, 403, "该账号已被永久封禁"+banSuffix(u.BanReason), nil)
			return nil
		}
		if u.BanUntil.Time.After(time.Now()) {
			hours := int(time.Until(u.BanUntil.Time).Hours()) + 1
			writeJSON(w, 403, fmt.Sprintf("该账号已被封禁，剩余 %d 小时", hours)+banSuffix(u.BanReason), nil)
			return nil
		}
		// 到期自动解封
		_, _ = db.Exec("UPDATE users SET status=0, ban_until=NULL, ban_reason='' WHERE id=?", u.ID)
		u.Status = 0
	}
	return u
}

func banSuffix(reason string) string {
	if reason == "" {
		return ""
	}
	return "：" + reason
}

func queryUserByToken(token string) *User {
	q := `SELECT id, username, email, password, token_expire, status, ban_until,
		IFNULL(ban_reason,''), IFNULL(client_app,'agent-workspace'), created_at,
		IFNULL(forum_role,0), IFNULL(avatar,''), client_info
		FROM users WHERE token=? LIMIT 1`
	row := db.QueryRow(q, token)
	u := &User{}
	err := row.Scan(&u.ID, &u.Username, &u.Email, &u.Password, &u.TokenExpire,
		&u.Status, &u.BanUntil, &u.BanReason, &u.ClientApp, &u.CreatedAt,
		&u.ForumRole, &u.Avatar, &u.ClientInfo)
	if err != nil {
		return nil
	}
	return u
}

func ensureSchema() {
	stmts := []string{
		"ALTER TABLE users ADD COLUMN IF NOT EXISTS avatar VARCHAR(255) NOT NULL DEFAULT ''",
		"ALTER TABLE users ADD COLUMN IF NOT EXISTS client_info TEXT NOT NULL DEFAULT ''",
		`CREATE TABLE IF NOT EXISTS forum_boards (
			id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
			name VARCHAR(50) NOT NULL, description VARCHAR(200) NOT NULL DEFAULT '',
			icon VARCHAR(30) NOT NULL DEFAULT 'chat', sort_order INT NOT NULL DEFAULT 0,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4`,
		`CREATE TABLE IF NOT EXISTS forum_posts (
			id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
			board_id INT UNSIGNED NOT NULL, user_id INT UNSIGNED NOT NULL,
			title VARCHAR(120) NOT NULL, content TEXT NOT NULL,
			reply_count INT UNSIGNED NOT NULL DEFAULT 0, view_count INT UNSIGNED NOT NULL DEFAULT 0,
			is_pinned TINYINT NOT NULL DEFAULT 0, is_essence TINYINT NOT NULL DEFAULT 0,
			status TINYINT NOT NULL DEFAULT 1, created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			KEY idx_board (board_id, status), KEY idx_user (user_id)
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4`,
		`CREATE TABLE IF NOT EXISTS forum_replies (
			id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
			post_id INT UNSIGNED NOT NULL, user_id INT UNSIGNED NOT NULL,
			content TEXT NOT NULL, status TINYINT NOT NULL DEFAULT 1,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			KEY idx_post (post_id, status)
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4`,
		"ALTER TABLE forum_posts ADD COLUMN IF NOT EXISTS attach_name VARCHAR(200) NOT NULL DEFAULT ''",
		"ALTER TABLE forum_posts ADD COLUMN IF NOT EXISTS attach_path VARCHAR(300) NOT NULL DEFAULT ''",
		"ALTER TABLE forum_posts ADD COLUMN IF NOT EXISTS attach_size INT UNSIGNED NOT NULL DEFAULT 0",
		"ALTER TABLE forum_replies ADD COLUMN IF NOT EXISTS attach_name VARCHAR(200) NOT NULL DEFAULT ''",
		"ALTER TABLE forum_replies ADD COLUMN IF NOT EXISTS attach_path VARCHAR(300) NOT NULL DEFAULT ''",
		"ALTER TABLE forum_replies ADD COLUMN IF NOT EXISTS attach_size INT UNSIGNED NOT NULL DEFAULT 0",
		"ALTER TABLE apps ADD COLUMN IF NOT EXISTS kind VARCHAR(16) NOT NULL DEFAULT 'app'",
	}
	for _, s := range stmts {
		if _, err := db.Exec(s); err != nil {
			log.Printf("schema warn: %v (%s)", err, s[:40])
		}
	}
	var c int
	_ = db.QueryRow("SELECT COUNT(*) FROM forum_boards").Scan(&c)
	if c == 0 {
		_, _ = db.Exec(`INSERT INTO forum_boards (name,description,icon,sort_order) VALUES
			('综合讨论','自由交流，随便聊聊','chat',10),
			('开发交流','编程、构建、AI 开发相关','code',20),
			('问题反馈','遇到 bug 或建议，来这里反馈','bug',30),
			('应用分享','分享你构建的 APK 与作品','apps',40)`)
	}
	_ = os.MkdirAll(uploadRoot+"/avatars", 0755)
	_ = os.MkdirAll(uploadRoot+"/forum", 0755)
}

func bcryptHash(p string) string {
	b, _ := bcrypt.GenerateFromPassword([]byte(p), bcrypt.DefaultCost)
	return string(b)
}

func bcryptVerify(p, hash string) bool {
	return bcrypt.CompareHashAndPassword([]byte(hash), []byte(p)) == nil
}

func clientIPv4(r *http.Request) string {
	x := r.Header.Get("X-Forwarded-For")
	if x != "" {
		return strings.TrimSpace(strings.Split(x, ",")[0])
	}
	ip := r.RemoteAddr
	if i := strings.LastIndex(ip, ":"); i >= 0 {
		ip = ip[:i]
	}
	return ip
}
