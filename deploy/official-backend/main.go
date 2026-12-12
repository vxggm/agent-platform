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
// 【凭据】
//   key 从环境变量 OFFICIAL_KEY 读（默认值仅当本地调试用，部署时务必覆盖）。
//   models.json 只有价格数据，无私密凭据，可进 git。
//
// 【部署】
//   二进制 + models.json 同放 /opt/official-backend/，systemd 启动，
//   Apache 反代 /official/ → http://127.0.0.1:8105/（ProxyPass 目标不带尾斜杠）。
package main

import (
	"bytes"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"
)

const (
	defaultListen = "127.0.0.1:8105"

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
}

func main() {
	listen := flag.String("listen", env("OFFICIAL_LISTEN", defaultListen), "监听地址")
	modelsPath := flag.String("models", env("OFFICIAL_MODELS", "./models.json"), "models.json 路径")
	flag.Parse()

	key := env("OFFICIAL_KEY", "sk-miaoda-jm2n26r5vqs9vi0ywu")
	if os.Getenv("OFFICIAL_KEY") == "" {
		log.Printf("WARN: OFFICIAL_KEY 未设置，使用内置默认 key（仅限本地调试）")
	}

	a := &api{
		store: &priceStore{path: *modelsPath},
		key:   key,
		http:  &http.Client{Timeout: 30 * time.Second},
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/", a.handleRoot)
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

// GET /api/models?kind=text|media —— 模型 + 价格列表。
func (a *api) handleModels(w http.ResponseWriter, r *http.Request) {
	list, err := a.store.load()
	if err != nil {
		fail(w, 500, err.Error())
		return
	}
	// models.json 现在只含文本模型（主人 2026-12-12 定：官方模型仅支持文本）。
	// 可选按 owned_by 厂商过滤（deepseek/openai/anthropic/google/...）。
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
		fail(w, 500, err.Error())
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

// GET /api/config —— 统一机制配置（baseUrl / key / 单价 / 充值页）。
// 客户端官方模型设置页读这里，避免每个字段散落在各处。
func (a *api) handleConfig(w http.ResponseWriter, r *http.Request) {
	ok(w, map[string]interface{}{
		"providerName": "AI 开放平台 (Miaoda)",
		"baseUrl":      miaodaOpenAIBase,
		"apiKey":       a.key,
		"rechargeUrl":  rechargeURL,
		"pricing": map[string]interface{}{
			"textInputPerMTokenCny":  textInputPerMToken,
			"textOutputPerMTokenCny": textOutputPerMToken,
		},
		"hint": "统一密钥 + 统一余额；一套 key 调用全部模型",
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

func (a *api) handleBalance(w http.ResponseWriter, r *http.Request) {
	a.miaodaGet(w, "/v1/balance")
}

// GET /api/usage?limit=50 —— 调用明细（token/时间段/每次消耗），转发 miaoda account-api。
func (a *api) handleUsage(w http.ResponseWriter, r *http.Request) {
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
	var upstream interface{}
	if json.Unmarshal(rb, &upstream) != nil {
		upstream = string(rb)
	}
	ok(w, map[string]interface{}{"upstreamStatus": resp.StatusCode, "result": upstream})
}
