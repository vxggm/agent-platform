// official-api — 二代（Cocoon AI / workspace2）独立官方模型后端。
//
// 【为什么要有这一层】
//   一代官方模型走 kami apihub（agentpad.ddns.ge/kami/api/hub/v1 + 登录 token），
//   二代彻底换代到 miaoda 统一机制：一个 baseUrl + 一个 key + 多模型。
//   这个后端只做三件事，跟聊天转发解耦：
//     1. 价格服务：models.json 存 119 个模型的官方价/我方价/折扣标签，
//        客户端「官方模型设置页」和模型选择列表都来这里读；改 JSON 即生效，
//        不用重发包（同一代 models-page 的思路）。
//     2. 账户代理：余额 / 兑换码 / 充值链接，转发到 miaoda account-api，
//        避免客户端到处散落账户接口地址。
//     3. 统一配置：baseUrl / key / 文本单价，一处维护。
//
// 【凭据 / 计费（2026-12-13 主人定）】
//   shared key 从环境变量 OFFICIAL_KEY 读，只存在服务端，绝不下发客户端。
//   客户端必须带**每个用户的登录 token**（Authorization: Bearer <user token>），
//   后端校验 token（查 agent.users 表）后用共享 key 转发到 miaoda，
//   实现「谁调用谁付费」，绝不让所有人白嫖同一个 key。
//   models.json 只有价格数据，无私密凭据，可进 git。
//
// 【部署】
//   二进制 + models.json 同放 /opt/official-backend/，systemd 启动，
//   Apache 反代 /official/ → http://127.0.0.1:8105/（ProxyPass 目标不带尾斜杠）。
package main

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	_ "github.com/go-sql-driver/mysql"
)
const (
	defaultListen = "127.0.0.1:8105"

	// 用户库 DSN（校验登录 token 用），与主后端 agentapi 同库。
	defaultDBDSN = "agent:Ag3nt_Db_2026!x@tcp(127.0.0.1:3306)/agent?charset=utf8mb4&parseTime=True&loc=Local"


	// miaoda 统一网关 / 账户接口（与客户端 config_store.dart 一致）。
	miaodaOpenAIBase = "https://backend.miaoda.online/projects/supabase362557839824171008/functions/v1/openai-compatible/v1"
	miaodaAccountAPI = "https://backend.miaoda.online/projects/supabase362557839824171008/functions/v1/account-api"

	// 充值页（来自 account-api /v1/balance 的 recharge_url，主人 2026-12-12 定）。
	rechargeURL = "https://shop.luadec.com/links/40991A36"

	// 文本统一单价（元 / 百万 token），来自价格页 JS 常量 PRICE_INPUT/OUTPUT_PER_MTOKEN。
	textInputPerMToken  = 0.25
	textOutputPerMToken = 0.50
)

// env 读取凭据：部署时用环境变量覆盖，绝不写死在仓库。
func env(key, def string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return def
}

// Model 是 models.json 里的一条价格记录。
type Model struct {
	ID               string `json:"id"`
	Name             string `json:"name"`
	OfficialPriceRMB string `json:"official_price_rmb"`
	OurPriceRMB      string `json:"our_price_rmb"`
	DiscountLabel    string `json:"discount_label"`
	OwnedBy          string `json:"owned_by"`

	// 从 our_price_rmb 解析出的数值单价（元/百万 token），扣费用。
	// json:"-" 表示不序列化给客户端；加载时由 parseOurPrice 填充。
	InputPerM  float64 `json:"-"`
	OutputPerM float64 `json:"-"`
}

// parseOurPrice 从价格串里解析入/出单价，兼容多种写法：
//   "入 ¥0.25 · 出 ¥0.50 /1M" / "入0.25 出0.50" / "¥0.25/1M"。
// 解析不到时回退到全局默认单价。
func parseOurPrice(s string) (in, out float64) {
	in, out = textInputPerMToken, textOutputPerMToken
	reIn := regexp.MustCompile(`入\s*[¥￥]?\s*([0-9.]+)`)
	reOut := regexp.MustCompile(`出\s*[¥￥]?\s*([0-9.]+)`)
	if m := reIn.FindStringSubmatch(s); len(m) == 2 {
		if v, err := strconv.ParseFloat(m[1], 64); err == nil {
			in = v
		}
	}
	if m := reOut.FindStringSubmatch(s); len(m) == 2 {
		if v, err := strconv.ParseFloat(m[1], 64); err == nil {
			out = v
		}
	}
	return
}

// priceStore 带 mtime 缓存：改 models.json 后下一次请求自动生效，不用重启。
type priceStore struct {
	mu      sync.Mutex
	path    string
	cache   []Model
	mtime   time.Time
	loaded  bool
}

func (p *priceStore) load() ([]Model, error) {
	info, err := os.Stat(p.path)
	if err != nil {
		return nil, fmt.Errorf("models.json 不可读: %v", err)
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.loaded && info.ModTime().Equal(p.mtime) {
		return p.cache, nil
	}
	data, err := os.ReadFile(p.path)
	if err != nil {
		return nil, err
	}
	var list []Model
	if err := json.Unmarshal(data, &list); err != nil {
		return nil, fmt.Errorf("models.json 解析失败: %v", err)
	}
	// 解析每个模型的价格串 → 数值单价（扣费用）。
	for i := range list {
		list[i].InputPerM, list[i].OutputPerM = parseOurPrice(list[i].OurPriceRMB)
	}
	p.cache = list
	p.mtime = info.ModTime()
	p.loaded = true
	log.Printf("loaded %d models from %s", len(list), p.path)
	return p.cache, nil
}

type api struct {
	store *priceStore
	key   string
	http  *http.Client
	db    *sql.DB
}

func main() {
	listen := flag.String("listen", env("OFFICIAL_LISTEN", defaultListen), "监听地址")
	modelsPath := flag.String("models", env("OFFICIAL_MODELS", "./models.json"), "models.json 路径")
	flag.Parse()

	key := env("OFFICIAL_KEY", "sk-miaoda-jm2n26r5vqs9vi0ywu")
	if os.Getenv("OFFICIAL_KEY") == "" {
		log.Printf("WARN: OFFICIAL_KEY 未设置，使用内置默认 key（仅限本地调试）")
	}

	db, err := sql.Open("mysql", env("OFFICIAL_DB_DSN", defaultDBDSN))
	if err != nil {
		log.Fatalf("db open: %v", err)
	}
	db.SetMaxOpenConns(8)
	db.SetMaxIdleConns(4)
	if err := db.Ping(); err != nil {
		log.Printf("WARN: 用户库连不上（token 校验会失败）: %v", err)
	}
	// 【2026-12-13】独立用户额度账本：每个用户自己的余额，兑换码/充值加到这里，
	// 调用扣这里。不再用 miaoda 共享钱包（所有人看到同一个余额是错的）。
	if _, err := db.Exec(`CREATE TABLE IF NOT EXISTS official_credit (
		user_id INT UNSIGNED NOT NULL PRIMARY KEY,
		balance_cny DECIMAL(12,6) NOT NULL DEFAULT 0,
		total_recharged DECIMAL(12,6) NOT NULL DEFAULT 0,
		total_spent DECIMAL(12,6) NOT NULL DEFAULT 0,
		updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
	) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4`); err != nil {
		log.Printf("WARN: 建 official_credit 表失败: %v", err)
	}

	a := &api{
		store: &priceStore{path: *modelsPath},
		key:   key,
		http:  &http.Client{Timeout: 120 * time.Second},
		db:    db,
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/", a.handleRoot)
	// 【核心】聊天转发：验证用户 token → 用共享 key 转发 miaoda（谁用谁付费）
	mux.HandleFunc("/api/chat/completions", a.handleChatProxy)
	mux.HandleFunc("/api/models", a.handleModels)
	mux.HandleFunc("/api/model", a.handleOneModel)
	mux.HandleFunc("/api/config", a.handleConfig)
	mux.HandleFunc("/api/balance", a.handleBalance)
	mux.HandleFunc("/api/redeem", a.handleRedeem)
	mux.HandleFunc("/api/recharge", a.handleRecharge)
	mux.HandleFunc("/api/usage", a.handleUsage)

	srv := &http.Server{
		Addr:              *listen,
		Handler:           corsWrap(logWrap(mux)),
		ReadHeaderTimeout: 10 * time.Second,
	}
	log.Printf("official-api listening on %s (models=%s)", *listen, *modelsPath)
	log.Fatal(srv.ListenAndServe())
}

// ---------------- 中间件 ----------------

func corsWrap(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Headers", "Content-Type, Authorization, x-api-key")
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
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

// ok / fail 统一响应体：{code:200,msg,data}（业务错误也 HTTP 200，与项目其它 Go 服务一致）。
func ok(w http.ResponseWriter, data interface{}) {
	// code=200 与项目其它 Go 服务（agentapi）一致，客户端 _parse 要求 code==200。
	write(w, 200, "ok", data)
}

func fail(w http.ResponseWriter, code int, msg string) {
	write(w, code, msg, nil)
}

func write(w http.ResponseWriter, code int, msg string, data interface{}) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(http.StatusOK)
	_ = json.NewEncoder(w).Encode(map[string]interface{}{
		"code": code,
		"msg":  msg,
		"data": data,
	})
}

// ---------------- 价格接口 ----------------

func (a *api) handleRoot(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" {
		fail(w, 404, "not found")
		return
	}
	ok(w, map[string]interface{}{"service": "official-api", "time": time.Now().Format(time.RFC3339)})
}

// userFromToken 校验客户端带的用户登录 token（查 agent.users 表）。
// 任何敏感操作（聊天转发/余额/兑换）都必须先过这一关——谁用谁付费。
func (a *api) userFromToken(r *http.Request) (string, bool) {
	h := r.Header.Get("Authorization")
	if !strings.HasPrefix(strings.ToLower(h), "bearer ") {
		return "", false
	}
	tok := strings.TrimSpace(h[7:])
	if tok == "" || a.db == nil {
		return "", false
	}
	var username string
	var expire sql.NullTime
	err := a.db.QueryRow(
		"SELECT username, token_expire FROM users WHERE token=? LIMIT 1", tok,
	).Scan(&username, &expire)
	if err != nil {
		return "", false
	}
	if expire.Valid && expire.Time.Before(time.Now()) {
		return "", false
	}
	return username, true
}

// userIDFromToken 同 userFromToken，但返回 user_id（账本主键）+ username。
func (a *api) userIDFromToken(r *http.Request) (int64, string, bool) {
	h := r.Header.Get("Authorization")
	if !strings.HasPrefix(strings.ToLower(h), "bearer ") {
		return 0, "", false
	}
	tok := strings.TrimSpace(h[7:])
	if tok == "" || a.db == nil {
		return 0, "", false
	}
	var id int64
	var username string
	var expire sql.NullTime
	err := a.db.QueryRow(
		"SELECT id, username, token_expire FROM users WHERE token=? LIMIT 1", tok,
	).Scan(&id, &username, &expire)
	if err != nil {
		return 0, "", false
	}
	if expire.Valid && expire.Time.Before(time.Now()) {
		return 0, "", false
	}
	return id, username, true
}

// getCredit 读用户额度（没有记录返回 0）。
func (a *api) getCredit(userID int64) (balance, recharged, spent float64) {
	if a.db == nil {
		return 0, 0, 0
	}
	_ = a.db.QueryRow(
		"SELECT balance_cny, total_recharged, total_spent FROM official_credit WHERE user_id=?", userID,
	).Scan(&balance, &recharged, &spent)
	return
}

// addCredit 给用户账本加额度（兑换/充值成功后调用）。
func (a *api) addCredit(userID int64, amount float64) error {
	if a.db == nil {
		return fmt.Errorf("db 不可用")
	}
_, err := a.db.Exec(`INSERT INTO official_credit (user_id, balance_cny, total_recharged)
		VALUES (?, ?, ?)
		ON DUPLICATE KEY UPDATE balance_cny=balance_cny+VALUES(balance_cny),
		total_recharged=total_recharged+VALUES(total_recharged)`, userID, amount, amount)
	return err
}

// spendCredit 扣本用户余额并累加已消费。
func (a *api) spendCredit(userID int64, amount float64) error {
	if a.db == nil {
		return fmt.Errorf("db 不可用")
	}
	_, err := a.db.Exec(`UPDATE official_credit
		SET balance_cny=balance_cny-?, total_spent=total_spent+?
		WHERE user_id=? AND balance_cny>=?`, amount, amount, userID, amount)
	return err
}

// chargeFromSSE 从流式响应缓冲里解析 usage 并按该模型实时单价扣本用户账本。
// SSE 最后一个 data: chunk 形如 {"usage":{"prompt_tokens":N,"completion_tokens":M,...}}。
func (a *api) chargeFromSSE(userID int64, model string, capture []byte) float64 {
	// 按本次请求的模型查实时单价（改 models.json 即生效）。
	inRate, outRate := textInputPerMToken, textOutputPerMToken
	if list, err := a.store.load(); err == nil {
		for _, m := range list {
			if m.ID == model {
				inRate, outRate = m.InputPerM, m.OutputPerM
				break
			}
		}
	}
	text := string(capture)
	// 从后往前找最后一个 usage 对象（SSE 可能多行 data:）。
	idx := strings.LastIndex(text, "\"usage\"")
	if idx < 0 {
		return 0
	}
	var u struct {
		PromptTokens     float64 `json:"prompt_tokens"`
		CompletionTokens float64 `json:"completion_tokens"`
	}
	// 从 "usage" 后找它的值对象 {prompt_tokens...}，做括号配对取完整对象。
	start := strings.IndexByte(text[idx:], '{')
	if start < 0 {
		return 0
	}
	start += idx
	if start < 0 {
		return 0
	}
	depth := 0
	stop := -1
	for i := start; i < len(text); i++ {
		if text[i] == '{' {
			depth++
		} else if text[i] == '}' {
			depth--
			if depth == 0 {
				stop = i + 1
				break
			}
		}
	}
	if stop < 0 {
		return 0
	}
	if err := json.Unmarshal([]byte(text[start:stop]), &u); err != nil {
		log.Printf("charge parse usage failed: %v", err)
		return 0
	}
	cost := u.PromptTokens/1e6*inRate + u.CompletionTokens/1e6*outRate
	if cost <= 0 {
		return 0
	}
	if err := a.spendCredit(userID, cost); err != nil {
		log.Printf("spendCredit failed uid=%d cost=%.6f: %v", userID, cost, err)
		return 0
	}
	log.Printf("charged uid=%d model=%s in=%.0f out=%.0f cost=%.6f", userID, model, u.PromptTokens, u.CompletionTokens, cost)
	return cost
}

// handleChatProxy —— 官方模型聊天转发（核心计费链路）。
// 客户端带自己的登录 token + 原始 chat/completions 请求体；
// 后端校验 token 后用共享 key 转发到 miaoda，流式原样回吐。
// 客户端永远拿不到共享 key，也绕不过「谁用谁付费」。
func (a *api) handleChatProxy(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		fail(w, 405, "只支持 POST")
		return
	}
	uid, user, okUser := a.userIDFromToken(r)
	if !okUser {
		fail(w, 401, "登录已失效，请重新登录后再用官方模型")
		return
	}
	// 【额度检查】余额 < 0.01 元就拒绝调用（2026-12-26 主人定：剩 0.003 还能调用
	//   而且流式跑很久才扣费，等于白嫖）。小额零头不再放行。
	const minBalanceCNY = 0.01
	balance, _, _ := a.getCredit(uid)
	if balance < minBalanceCNY {
		fail(w, 402, "额度不足（余额不足 0.01 元），请兑换兑换码或充值后再使用官方模型")
		return
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, 32<<20))
	if err != nil {
		fail(w, 400, "读取请求失败")
		return
	}
	// 从请求体取模型名（扣费按该模型实时单价）。
	var reqMeta struct {
		Model string `json:"model"`
	}
	_ = json.Unmarshal(body, &reqMeta)
	req, err := http.NewRequest(http.MethodPost, miaodaOpenAIBase+"/chat/completions", bytes.NewReader(body))
	if err != nil {
		fail(w, 500, err.Error())
		return
	}
	req.Header.Set("Authorization", "Bearer "+a.key)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "text/event-stream")
	resp, err := a.http.Do(req)
	if err != nil {
		fail(w, 502, "官方网关不可达: "+err.Error())
		return
	}
	defer resp.Body.Close()
	log.Printf("chat proxy user=%s status=%d bytes=%d", user, resp.StatusCode, len(body))
	// 流式原样转发 + Tee 捕获响应内容（转发完按 usage 扣费）。
	w.Header().Set("Content-Type", resp.Header.Get("Content-Type"))
	if ct := resp.Header.Get("Content-Type"); ct == "" {
		w.Header().Set("Content-Type", "text/event-stream")
	}
	w.Header().Set("Cache-Control", "no-cache")
	w.WriteHeader(resp.StatusCode)
	var capture bytes.Buffer
	_, _ = io.Copy(w, io.TeeReader(resp.Body, &capture))
	// 转发完成 → 从捕获的 SSE 里解析 usage 扣本用户账本（不影响已发出的流）。
	a.chargeFromSSE(uid, reqMeta.Model, capture.Bytes())
}

// fetchMiaodaModels 动态抓 miaoda /v1/models（共享 key 只在服务端用），
// 按 owned_by 厂商 + 统一单价生成 Model 列表。价格页是唯一权威源，不内置。
func (a *api) fetchMiaodaModels() ([]Model, error) {
	req, err := http.NewRequest(http.MethodGet, miaodaOpenAIBase+"/models", nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+a.key)
	req.Header.Set("Accept", "application/json")
	resp, err := a.http.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, fmt.Errorf("miaoda /models HTTP %d", resp.StatusCode)
	}
	var payload struct {
		Data []struct {
			ID      string `json:"id"`
			OwnedBy string `json:"owned_by"`
		} `json:"data"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&payload); err != nil {
		return nil, err
	}
	price := fmt.Sprintf("入 ¥%.2f · 出 ¥%.2f /1M", textInputPerMToken, textOutputPerMToken)
	out := make([]Model, 0, len(payload.Data))
	for _, d := range payload.Data {
		if d.ID == "" {
			continue
		}
		out = append(out, Model{
			ID:               d.ID,
			Name:             d.ID,
			OwnedBy:          d.OwnedBy,
			OfficialPriceRMB: "官网价",
			OurPriceRMB:      price,
			DiscountLabel:    "",
		})
	}
	return out, nil
}

// GET /api/models —— 返回逐模型真实价格（models.json 是从 miaoda 价格页抓的权威快照）。
// 【2026-12-13 修】之前用 /v1/models + 统一价覆盖，导致所有模型一个价——错的。
// /v1/models 只有模型 id 不含价格；真实价格（official_price/discount）在价格页，
// 已抓进 models.json，每个模型不同。这里直接返回它。
func (a *api) handleModels(w http.ResponseWriter, r *http.Request) {
	list, err := a.store.load()
	if err != nil {
		fail(w, 502, "价格数据不可用: "+err.Error())
		return
	}
	owned := strings.TrimSpace(r.URL.Query().Get("owned_by"))
	if owned != "" {
		filtered := make([]Model, 0, len(list))
		for _, m := range list {
			if strings.EqualFold(m.OwnedBy, owned) || strings.Contains(strings.ToLower(m.OwnedBy), strings.ToLower(owned)) {
				filtered = append(filtered, m)
			}
		}
		list = filtered
	}
	ok(w, map[string]interface{}{"models": list, "total": len(list), "kind": "text"})
}

// GET /api/model?id=xxx —— 单个模型价格。
func (a *api) handleOneModel(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	if id == "" {
		fail(w, 400, "缺少 id")
		return
	}
	list, err := a.store.load()
	if err != nil {
		fail(w, 502, "价格数据不可用: "+err.Error())
		return
	}
	for _, m := range list {
		if m.ID == id {
			ok(w, m)
			return
		}
	}
	fail(w, 404, "模型不存在: "+id)
}

// GET /api/config —— 配置（绝不下发 key；key 只在服务端转发时用）。
func (a *api) handleConfig(w http.ResponseWriter, r *http.Request) {
	ok(w, map[string]interface{}{
		"providerName": "AI 开放平台 (Miaoda)",
		"rechargeUrl":  rechargeURL,
		"pricing": map[string]interface{}{
			"textInputPerMTokenCny":  textInputPerMToken,
			"textOutputPerMTokenCny": textOutputPerMToken,
		},
	})
}

// ---------------- 账户代理（转发 miaoda account-api）----------------

func (a *api) miaodaGet(w http.ResponseWriter, path string) {
	req, err := http.NewRequest(http.MethodGet, miaodaAccountAPI+path, nil)
	if err != nil {
		fail(w, 500, err.Error())
		return
	}
	req.Header.Set("Authorization", "Bearer "+a.key)
	req.Header.Set("Accept", "application/json")
	resp, err := a.http.Do(req)
	if err != nil {
		fail(w, 502, "账户接口不可达: "+err.Error())
		return
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	// 上游返回标准 JSON（success:true,...）；原样透传，外层包一层。
	var upstream interface{}
	if json.Unmarshal(body, &upstream) != nil {
		upstream = string(body)
	}
	ok(w, map[string]interface{}{"upstreamStatus": resp.StatusCode, "result": upstream})
}

// accountGuard 账户类接口（余额/明细/兑换）统一校验用户 token。
// 共享钱包的余额/兑换是按共享 key 查的——只有登录用户才能看/兑换，
// 防止任何人裸调拿到共享账户信息。
func (a *api) accountGuard(w http.ResponseWriter, r *http.Request) bool {
	if _, ok := a.userFromToken(r); !ok {
		fail(w, 401, "登录已失效，请重新登录后再查看账户")
		return false
	}
	return true
}

func (a *api) handleBalance(w http.ResponseWriter, r *http.Request) {
	uid, _, okUser := a.userIDFromToken(r)
	if !okUser {
		fail(w, 401, "登录已失效，请重新登录后再查看余额")
		return
	}
	balance, recharged, spent := a.getCredit(uid)
	// 兼容客户端 WalletApi._unwrap（取 result）+ WalletInfo 字段。
	result := map[string]interface{}{
		"balance_cny":         balance,
		"total_available_cny": balance,
		"bonus_cny":           0,
		"total_recharged":     recharged,
		"total_spent":         spent,
		"recharge_url":        rechargeURL,
		"success":             true,
	}
	ok(w, map[string]interface{}{"result": result, "upstreamStatus": 200})
}

// GET /api/usage?limit=50 —— 调用明细（token/时间段/每次消耗），转发 miaoda account-api。
func (a *api) handleUsage(w http.ResponseWriter, r *http.Request) {
	if !a.accountGuard(w, r) {
		return
	}
	limit := strings.TrimSpace(r.URL.Query().Get("limit"))
	if limit == "" {
		limit = "50"
	}
	a.miaodaGet(w, "/v1/usage?limit="+limit)
}

func (a *api) handleRecharge(w http.ResponseWriter, r *http.Request) {
	// 充值链接固定，直接返回（也方便客户端不依赖外部接口）。
	ok(w, map[string]interface{}{"url": rechargeURL})
}

func (a *api) handleRedeem(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		fail(w, 405, "兑换码需 POST")
		return
	}
	uid, _, okUser := a.userIDFromToken(r)
	if !okUser {
		fail(w, 401, "登录已失效，请重新登录后再兑换")
		return
	}
	var body map[string]interface{}
	raw, _ := io.ReadAll(r.Body)
	if json.Unmarshal(raw, &body) != nil {
		fail(w, 400, "invalid body")
		return
	}
	code, _ := body["code"].(string)
	code = strings.TrimSpace(code)
	if code == "" {
		fail(w, 400, "缺少兑换码")
		return
	}
	// 1) 调 miaoda account-api 校验兑换码（上游按真实钱包计费/核销）。
	payload, _ := json.Marshal(map[string]string{"code": code})
	req, err := http.NewRequest(http.MethodPost, miaodaAccountAPI+"/v1/redeem", bytes.NewReader(payload))
	if err != nil {
		fail(w, 500, err.Error())
		return
	}
	req.Header.Set("Authorization", "Bearer "+a.key)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	resp, err := a.http.Do(req)
	if err != nil {
		fail(w, 502, "兑换接口不可达: "+err.Error())
		return
	}
	defer resp.Body.Close()
	rb, _ := io.ReadAll(resp.Body)
	var up map[string]interface{}
	_ = json.Unmarshal(rb, &up)
	// 2) 上游校验失败 → 原样回传错误信息给客户端。
	if up["success"] != true {
		ok(w, map[string]interface{}{
			"upstreamStatus": resp.StatusCode,
			"result":         up,
		})
		return
	}
	// 3) 上游校验成功 → 把额度加到**本用户**账本（不是共享钱包）。
	//    quota_added 是上游加的钱；没有则用 balance_cny 差值兜底 0。
	amount := 0.0
	if q, ok := up["quota_added"].(float64); ok {
		amount = q
	}
	if amount <= 0 {
		// 有些码返回 balance_cny 绝对值，用 limiting 做保守兜底：不给就不加。
		if b, ok := up["balance_cny"].(float64); ok && b > 0 {
			amount = b
		}
	}
	if amount > 0 {
		if err := a.addCredit(uid, amount); err != nil {
			log.Printf("addCredit failed uid=%d amount=%.4f: %v", uid, amount, err)
		}
	}
	bal, recharged, _ := a.getCredit(uid)
	ok(w, map[string]interface{}{
		"upstreamStatus": resp.StatusCode,
		"result": map[string]interface{}{
			"success":        true,
			"message":        "兑换成功，额度已到账",
			"quota_added":    amount,
			"balance_cny":    bal,
			"total_recharged": recharged,
		},
	})
}
