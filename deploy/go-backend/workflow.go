// workflow.go — APK 端公共工作流工具后端（2026-12-26）。
//
// 【定位】
//   APK 用户在自己的登录态下：建公共仓库 / 上传源码 / 看提交记录 / 快照一键恢复 /
//   触发 GitHub Actions 工作流，每个用户在一个公共 CI 仓库里分一个独立分支。
//
// 【铁律】
//   · GitHub token 只在服务器读 /root/.ws_gh_token（GH_TOKEN_FILE 可覆盖），
//     绝不进数据库、响应体、git 仓库或 APK。
//   · 所有接口走 requireUser，用户只能操作自己的 user-<id> 分支和自己建的仓库。
//   · 响应格式与 PHP 原版一致：{"code":200,"msg":"...","data":{...}}。
//
// 【接口】
//   POST /api/wf_info.php      当前用户分支 / 公共仓库 / 工作流
//   POST /api/wf_repo.php      action=create|list  建公共仓库并自动装 CI 工作流
//   POST /api/wf_branch.php    action=ensure|list  用户专属分支
//   POST /api/wf_upload.php    上传文件（multipart 或 JSON base64，一次提交）
//   POST /api/wf_files.php     action=list|read    浏览分支文件树 / 读文件
//   POST /api/wf_commits.php   提交记录
//   POST /api/wf_snapshot.php  action=create|list|restore  快照与一键恢复
//   POST /api/wf_workflow.php  action=list|dispatch|runs   工作流控制
package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const (
	ghAPIBase      = "https://api.github.com"
	ghTokenDefault = "/root/.ws_gh_token"
	// 公共 CI 仓库：所有人共用一个公共仓库，每人一条独立分支 user-<uid>。
	wfSharedOwner = "wo-shi-gay"
	wfSharedRepo  = "agentpad-workflows"
	wfMaxFileSize = 20 << 20 // 单文件 20MB（base64 走 JSON）
	wfMaxFiles    = 100
)

var (
	reWfPath = regexp.MustCompile(`^[A-Za-z0-9_./-]+$`)
	reWfName = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{1,48}$`)
)

func shortSHA(s string) string {
	if len(s) > 7 {
		return s[:7]
	}
	return s
}

// ---------- GitHub REST 最小客户端 ----------

func ghToken() string {
	p := os.Getenv("GH_TOKEN_FILE")
	if p == "" {
		p = ghTokenDefault
	}
	b, err := os.ReadFile(p)
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

// ghDo 发一个 GitHub API 请求，返回状态码与解析后的 JSON（map 或 slice）。
func ghDo(method, path string, body interface{}) (int, interface{}, error) {
	return ghDoRaw(method, path, body)
}

// ghDoRaw 与 ghDo 同，但保留 HTTP 状态码（dispatches 成功返回 204 空体）。
func ghDoRaw(method, path string, body interface{}) (int, interface{}, error) {
	tok := ghToken()
	if tok == "" {
		return 0, nil, fmt.Errorf("服务器未配置 GitHub token")
	}
	var rdr io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return 0, nil, err
		}
		rdr = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, ghAPIBase+path, rdr)
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("Authorization", "Bearer "+tok)
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("X-GitHub-Api-Version", "2022-11-28")
	req.Header.Set("User-Agent", "agentpad-workflow-backend")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	client := &http.Client{Timeout: 45 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
	if err != nil {
		return resp.StatusCode, nil, err
	}
	var v interface{}
	if len(raw) > 0 {
		_ = json.Unmarshal(raw, &v)
	}
	if resp.StatusCode >= 400 {
		msg := ""
		if m, ok := v.(map[string]interface{}); ok {
			msg = str(m["message"])
		}
		return resp.StatusCode, v, fmt.Errorf("GitHub %d: %s", resp.StatusCode, msg)
	}
	return resp.StatusCode, v, nil
}

func ghMap(v interface{}) map[string]interface{} {
	if m, ok := v.(map[string]interface{}); ok {
		return m
	}
	return map[string]interface{}{}
}

func ghSlice(v interface{}) []interface{} {
	if s, ok := v.([]interface{}); ok {
		return s
	}
	return nil
}

func ghErr(w http.ResponseWriter, err error) {
	log.Printf("workflow github err: %v", err)
	writeJSON(w, 502, "GitHub 操作失败："+err.Error(), nil)
}

// ---------- 表结构 ----------

func ensureWorkflowSchema() {
	stmts := []string{
		`CREATE TABLE IF NOT EXISTS wf_repos (
			id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
			user_id INT UNSIGNED NOT NULL,
			repo_full_name VARCHAR(150) NOT NULL,
			default_branch VARCHAR(100) NOT NULL DEFAULT 'main',
			kind VARCHAR(20) NOT NULL DEFAULT 'own_repo',
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			UNIQUE KEY uk_wf_repo (user_id, repo_full_name),
			KEY idx_wf_user (user_id)
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4`,
		`CREATE TABLE IF NOT EXISTS wf_snapshots (
			id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
			user_id INT UNSIGNED NOT NULL,
			repo_full_name VARCHAR(150) NOT NULL,
			branch VARCHAR(100) NOT NULL,
			sha VARCHAR(40) NOT NULL,
			name VARCHAR(100) NOT NULL,
			note VARCHAR(300) NOT NULL DEFAULT '',
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			KEY idx_wf_snap (user_id, repo_full_name, branch)
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4`,
	}
	for _, s := range stmts {
		if _, err := db.Exec(s); err != nil {
			log.Printf("ensureWorkflowSchema: %v", err)
		}
	}
}

// ---------- 分支 / 仓库归属 ----------

func userBranch(uid int) string {
	return fmt.Sprintf("user-%d", uid)
}

// wfScope 从请求解析目标仓库与分支，并强制归属校验。
// 不传 repo 时默认公共 CI 仓库 + 用户专属分支；传 repo 时必须属于当前用户。
type wfScope struct {
	Owner  string
	Repo   string
	Branch string
	Full   string
}

func parseWfScope(w http.ResponseWriter, r *http.Request, b map[string]interface{}, u *User, shared bool) *wfScope {
	repo := str(b["repo"])
	branch := str(b["branch"])
	if repo == "" {
		if !shared {
			writeJSON(w, 400, "缺少 repo 参数", nil)
			return nil
		}
		return &wfScope{
			Owner: wfSharedOwner, Repo: wfSharedRepo,
			Branch: userBranch(u.ID),
			Full:   wfSharedOwner + "/" + wfSharedRepo,
		}
	}
	if strings.Contains(repo, "/") {
		parts := strings.SplitN(repo, "/", 2)
		repo = parts[1]
	}
	if !reWfName.MatchString(repo) {
		writeJSON(w, 400, "仓库名不合法", nil)
		return nil
	}
	full := wfSharedOwner + "/" + repo
	var ownerDB int
	err := db.QueryRow("SELECT user_id FROM wf_repos WHERE user_id=? AND repo_full_name=?", u.ID, full).Scan(&ownerDB)
	if err != nil {
		writeJSON(w, 403, "无权操作该仓库", nil)
		return nil
	}
	if branch == "" {
		branch = "main"
	}
	return &wfScope{Owner: wfSharedOwner, Repo: repo, Branch: branch, Full: full}
}

// ensureBranch 确保分支存在（不存在则从 main 拉一条），返回分支头 commit sha。
func ensureBranch(sc *wfScope) (string, error) {
	_, v, err := ghDo("GET", fmt.Sprintf("/repos/%s/git/ref/heads/%s", sc.Full, url.PathEscape(sc.Branch)), nil)
	if err == nil {
		return str(ghMap(ghMap(v)["object"])["sha"]), nil
	}
	// 拿默认分支头作为基点
	_, rv, err := ghDo("GET", "/repos/"+sc.Full, nil)
	if err != nil {
		return "", err
	}
	base := str(ghMap(rv)["default_branch"])
	if base == "" {
		base = "main"
	}
	_, bv, err := ghDo("GET", fmt.Sprintf("/repos/%s/git/ref/heads/%s", sc.Full, url.PathEscape(base)), nil)
	if err != nil {
		return "", err
	}
	sha := str(ghMap(ghMap(bv)["object"])["sha"])
	if sha == "" {
		return "", fmt.Errorf("基点分支 %s 无提交", base)
	}
	_, _, err = ghDo("POST", "/repos/"+sc.Full+"/git/refs", map[string]interface{}{
		"ref": "refs/heads/" + sc.Branch, "sha": sha,
	})
	if err != nil {
		// 并发创建时可能已存在，再查一次
		_, v2, e2 := ghDo("GET", fmt.Sprintf("/repos/%s/git/ref/heads/%s", sc.Full, url.PathEscape(sc.Branch)), nil)
		if e2 != nil {
			return "", err
		}
		return str(ghMap(ghMap(v2)["object"])["sha"]), nil
	}
	return sha, nil
}

// ---------- Git Data 一次提交多文件 ----------

type wfFile struct {
	Path string
	Data []byte
	Del  bool
}

func normalizeWfPath(p string) (string, error) {
	p = strings.TrimSpace(p)
	p = strings.ReplaceAll(p, "\\", "/")
	p = strings.TrimLeft(p, "/")
	if p == "" || strings.Contains(p, "..") || strings.Contains(p, "//") || !reWfPath.MatchString(p) {
		return "", fmt.Errorf("文件路径不合法：%s", p)
	}
	return p, nil
}

// commitFiles 用 Git Data API 把 files 作为一次 commit 推到 sc.Branch。
func commitFiles(sc *wfScope, message string, files []wfFile) (string, error) {
	if message == "" {
		message = "update from AgentPad"
	}
	head, err := ensureBranch(sc)
	if err != nil {
		return "", err
	}
	_, cv, err := ghDo("GET", "/repos/"+sc.Full+"/git/commits/"+head, nil)
	if err != nil {
		return "", err
	}
	baseTree := str(ghMap(ghMap(cv)["tree"])["sha"])
	entries := make([]map[string]interface{}, 0, len(files))
	for _, f := range files {
		ent := map[string]interface{}{"path": f.Path, "mode": "100644", "type": "blob"}
		if f.Del {
			ent["sha"] = nil
		} else {
			_, bv, err := ghDo("POST", "/repos/"+sc.Full+"/git/blobs", map[string]interface{}{
				"content": base64.StdEncoding.EncodeToString(f.Data), "encoding": "base64",
			})
			if err != nil {
				return "", err
			}
			ent["sha"] = str(ghMap(bv)["sha"])
		}
		entries = append(entries, ent)
	}
	_, tv, err := ghDo("POST", "/repos/"+sc.Full+"/git/trees", map[string]interface{}{
		"base_tree": baseTree, "tree": entries,
	})
	if err != nil {
		return "", err
	}
	treeSHA := str(ghMap(tv)["sha"])
	_, nv, err := ghDo("POST", "/repos/"+sc.Full+"/git/commits", map[string]interface{}{
		"message": message, "tree": treeSHA, "parents": []string{head},
	})
	if err != nil {
		return "", err
	}
	newSHA := str(ghMap(nv)["sha"])
	_, _, err = ghDo("PATCH", fmt.Sprintf("/repos/%s/git/refs/heads/%s", sc.Full, url.PathEscape(sc.Branch)), map[string]interface{}{
		"sha": newSHA, "force": false,
	})
	if err != nil {
		return "", err
	}
	return newSHA, nil
}

// 公共 CI 工作流模板（push 任意分支 + 手动触发）。
const wfDefaultWorkflow = `name: AgentPad Flutter Build
on:
  push:
    branches: ['**']
  workflow_dispatch:
    inputs:
      platforms:
        description: '要构建的平台'
        required: false
        default: 'android'
permissions:
  contents: read
jobs:
  build:
    runs-on: ubuntu-latest
    timeout-minutes: 90
    steps:
      - uses: actions/checkout@v4
      - uses: subosito/flutter-action@v2
        with:
          flutter-version: '3.50.1'
          channel: stable
      - name: Flutter pub get
        run: flutter pub get || true
      - name: Analyze
        run: flutter analyze lib || true
      - name: Build Android APK
        run: flutter build apk --release || true
      - name: Upload APK
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: agentpad-apk
          path: build/app/outputs/flutter-apk/*.apk
          if-no-files-found: ignore
`

// ---------- 接口实现 ----------

func handleWfInfo(w http.ResponseWriter, r *http.Request) {
	b := reqBody(r)
	u := requireUser(w, r, b)
	if u == nil {
		return
	}
	branch := userBranch(u.ID)
	sc := &wfScope{Owner: wfSharedOwner, Repo: wfSharedRepo, Branch: branch, Full: wfSharedOwner + "/" + wfSharedRepo}
	head, _ := ensureBranch(sc)
	_, wv, err := ghDo("GET", "/repos/"+sc.Full+"/actions/workflows", nil)
	workflows := make([]map[string]interface{}, 0)
	if err == nil {
		for _, x := range ghSlice(ghMap(wv)["workflows"]) {
			m := ghMap(x)
			workflows = append(workflows, map[string]interface{}{
				"id": m["id"], "name": m["name"], "path": m["path"],
			})
		}
	}
	writeJSON(w, 200, "ok", map[string]interface{}{
		"user_id":         u.ID,
		"username":        u.Username,
		"shared_repo":     sc.Full,
		"shared_url":      "https://github.com/" + sc.Full,
		"branch":          branch,
		"branch_head_sha": head,
		"branch_url":      "https://github.com/" + sc.Full + "/tree/" + branch,
		"workflows":       workflows,
	})
}

func handleWfRepo(w http.ResponseWriter, r *http.Request) {
	b := reqBody(r)
	u := requireUser(w, r, b)
	if u == nil {
		return
	}
	action := str(b["action"])
	switch action {
	case "list":
		rows, err := db.Query(`SELECT repo_full_name, default_branch, kind, created_at
			FROM wf_repos WHERE user_id=? ORDER BY id DESC`, u.ID)
		if err != nil {
			writeJSON(w, 500, "查询失败", nil)
			return
		}
		defer rows.Close()
		out := make([]map[string]interface{}, 0)
		for rows.Next() {
			var full, branch, kind string
			var created time.Time
			if rows.Scan(&full, &branch, &kind, &created) == nil {
				out = append(out, map[string]interface{}{
					"repo": full, "name": strings.Split(full, "/")[1], "branch": branch,
					"kind": kind, "url": "https://github.com/" + full,
					"created_at": created.Format(time.RFC3339),
				})
			}
		}
		writeJSON(w, 200, "ok", map[string]interface{}{"repos": out})
	case "create":
		name := strings.ToLower(strings.TrimSpace(str(b["name"])))
		if !reWfName.MatchString(name) {
			writeJSON(w, 400, "仓库名需 2-49 位小写字母、数字或连字符，且以字母数字开头", nil)
			return
		}
		full := wfSharedOwner + "/" + name
		var cnt int
		_ = db.QueryRow("SELECT COUNT(*) FROM wf_repos WHERE user_id=?", u.ID).Scan(&cnt)
		if cnt >= 20 {
			writeJSON(w, 403, "最多创建 20 个公共仓库", nil)
			return
		}
		_, _, err := ghDo("POST", "/user/repos", map[string]interface{}{
			"name": name, "private": false, "auto_init": true,
			"description": "AgentPad public workflow workspace",
		})
		if err != nil {
			ghErr(w, err)
			return
		}
		// 自动装上公共 CI 工作流
		sc := &wfScope{Owner: wfSharedOwner, Repo: name, Branch: "main", Full: full}
		_, _ = commitFiles(sc, "init: AgentPad workflow", []wfFile{
			{Path: ".github/workflows/agentpad.yml", Data: []byte(wfDefaultWorkflow)},
		})
		_, _ = db.Exec(`INSERT IGNORE INTO wf_repos (user_id,repo_full_name,default_branch,kind) VALUES (?,?,?,'own_repo')`,
			u.ID, full, "main")
		writeJSON(w, 200, "创建成功", map[string]interface{}{
			"repo": full, "name": name, "branch": "main",
			"url": "https://github.com/" + full,
			"workflow": ".github/workflows/agentpad.yml",
		})
	default:
		writeJSON(w, 400, "action 需为 create 或 list", nil)
	}
}

func handleWfBranch(w http.ResponseWriter, r *http.Request) {
	b := reqBody(r)
	u := requireUser(w, r, b)
	if u == nil {
		return
	}
	action := str(b["action"])
	if action == "" {
		action = "ensure"
	}
	sc := &wfScope{Owner: wfSharedOwner, Repo: wfSharedRepo, Branch: userBranch(u.ID), Full: wfSharedOwner + "/" + wfSharedRepo}
	switch action {
	case "ensure":
		head, err := ensureBranch(sc)
		if err != nil {
			ghErr(w, err)
			return
		}
		writeJSON(w, 200, "ok", map[string]interface{}{
			"repo": sc.Full, "branch": sc.Branch, "head_sha": head,
			"url": "https://github.com/" + sc.Full + "/tree/" + sc.Branch,
		})
	case "list":
		_, v, err := ghDo("GET", "/repos/"+sc.Full+"/branches?per_page=100", nil)
		if err != nil {
			ghErr(w, err)
			return
		}
		out := make([]map[string]interface{}, 0)
		for _, x := range ghSlice(v) {
			m := ghMap(x)
			out = append(out, map[string]interface{}{
				"name": str(m["name"]),
				"sha":  str(ghMap(m["commit"])["sha"]),
				"mine": str(m["name"]) == sc.Branch,
			})
		}
		writeJSON(w, 200, "ok", map[string]interface{}{"branches": out, "my_branch": sc.Branch})
	default:
		writeJSON(w, 400, "action 需为 ensure 或 list", nil)
	}
}

func collectWfFiles(r *http.Request, b map[string]interface{}) ([]wfFile, error) {
	files := make([]wfFile, 0)
	if strings.Contains(r.Header.Get("Content-Type"), "multipart/form-data") {
		if err := r.ParseMultipartForm(wfMaxFileSize + 1<<20); err != nil {
			return nil, fmt.Errorf("表单解析失败: %v", err)
		}
		fhs := r.MultipartForm.File["file"]
		if len(fhs) == 0 {
			fhs = r.MultipartForm.File["files"]
		}
		for _, fh := range fhs {
			if fh.Size > wfMaxFileSize {
				return nil, fmt.Errorf("文件 %s 超过 20MB", fh.Filename)
			}
			var p string
			var err error
			paths := r.MultipartForm.Value["path"]
			if len(paths) > 0 && str(paths[0]) != "" {
				p, err = normalizeWfPath(str(paths[0]))
			} else {
				p, err = normalizeWfPath(fh.Filename)
			}
			if err != nil {
				return nil, err
			}
			f, err := fh.Open()
			if err != nil {
				return nil, err
			}
			data, err := io.ReadAll(io.LimitReader(f, wfMaxFileSize+1))
			_ = f.Close()
			if err != nil {
				return nil, err
			}
			if len(data) > wfMaxFileSize {
				return nil, fmt.Errorf("文件 %s 超过 20MB", p)
			}
			files = append(files, wfFile{Path: p, Data: data})
		}
	} else {
		// JSON：{"path":"a.txt","content_b64":"..."} 或 {"files":[{"path":...,"content_b64":...,"delete":true}],"message":"..."}
		type item struct {
			Path       string `json:"path"`
			ContentB64 string `json:"content_b64"`
			Content    string `json:"content"`
			Delete     bool   `json:"delete"`
		}
		var items []item
		if arr, ok := b["files"].([]interface{}); ok {
			raw, _ := json.Marshal(arr)
			_ = json.Unmarshal(raw, &items)
		} else if p := str(b["path"]); p != "" {
			items = []item{{Path: p, ContentB64: str(b["content_b64"]), Content: str(b["content"]), Delete: str(b["delete"]) == "1" || str(b["delete"]) == "true"}}
		}
		for _, it := range items {
			p, err := normalizeWfPath(it.Path)
			if err != nil {
				return nil, err
			}
			f := wfFile{Path: p, Del: it.Delete}
			if !it.Delete {
				var data []byte
				if it.ContentB64 != "" {
					data, err = base64.StdEncoding.DecodeString(it.ContentB64)
				} else {
					data = []byte(it.Content)
				}
				if err != nil {
					return nil, fmt.Errorf("base64 解码失败: %s", p)
				}
				if len(data) > wfMaxFileSize {
					return nil, fmt.Errorf("文件 %s 超过 20MB", p)
				}
				f.Data = data
			}
			files = append(files, f)
		}
	}
	if len(files) == 0 {
		return nil, fmt.Errorf("没有可上传的文件")
	}
	if len(files) > wfMaxFiles {
		return nil, fmt.Errorf("单次最多 %d 个文件", wfMaxFiles)
	}
	return files, nil
}

func handleWfUpload(w http.ResponseWriter, r *http.Request) {
	b := reqBody(r)
	u := requireUser(w, r, b)
	if u == nil {
		return
	}
	sc := parseWfScope(w, r, b, u, true)
	if sc == nil {
		return
	}
	files, err := collectWfFiles(r, b)
	if err != nil {
		writeJSON(w, 400, err.Error(), nil)
		return
	}
	msg := str(b["message"])
	if strings.Contains(r.Header.Get("Content-Type"), "multipart/form-data") && r.MultipartForm != nil {
		if m := r.MultipartForm.Value["message"]; len(m) > 0 && m[0] != "" {
			msg = m[0]
		}
	}
	sha, err := commitFiles(sc, msg, files)
	if err != nil {
		ghErr(w, err)
		return
	}
	paths := make([]string, 0, len(files))
	for _, f := range files {
		paths = append(paths, f.Path)
	}
	writeJSON(w, 200, "上传成功", map[string]interface{}{
		"repo": sc.Full, "branch": sc.Branch, "commit_sha": sha,
		"files": paths, "commit_url": fmt.Sprintf("https://github.com/%s/commit/%s", sc.Full, sha),
	})
}

func handleWfFiles(w http.ResponseWriter, r *http.Request) {
	b := reqBody(r)
	u := requireUser(w, r, b)
	if u == nil {
		return
	}
	sc := parseWfScope(w, r, b, u, true)
	if sc == nil {
		return
	}
	switch str(b["action"]) {
	case "list":
		_, v, err := ghDo("GET", fmt.Sprintf("/repos/%s/git/trees/%s?recursive=1", sc.Full, url.PathEscape(sc.Branch)), nil)
		if err != nil {
			ghErr(w, err)
			return
		}
		out := make([]map[string]interface{}, 0)
		for _, x := range ghSlice(ghMap(v)["tree"]) {
			m := ghMap(x)
			if str(m["type"]) != "blob" {
				continue
			}
			out = append(out, map[string]interface{}{
				"path": str(m["path"]), "size": m["size"], "sha": str(m["sha"]),
				"url": fmt.Sprintf("https://github.com/%s/blob/%s/%s", sc.Full, sc.Branch, str(m["path"])),
			})
		}
		writeJSON(w, 200, "ok", map[string]interface{}{"files": out})
	case "read":
		p, err := normalizeWfPath(str(b["path"]))
		if err != nil {
			writeJSON(w, 400, err.Error(), nil)
			return
		}
		_, v, err := ghDo("GET", fmt.Sprintf("/repos/%s/contents/%s?ref=%s", sc.Full, p, url.PathEscape(sc.Branch)), nil)
		if err != nil {
			ghErr(w, err)
			return
		}
		m := ghMap(v)
		content := str(m["content"])
		enc := str(m["encoding"])
		if enc == "base64" {
			if raw, e := base64.StdEncoding.DecodeString(strings.ReplaceAll(content, "\n", "")); e == nil {
				content = string(raw)
			}
		}
		writeJSON(w, 200, "ok", map[string]interface{}{
			"path": p, "content": content, "sha": str(m["sha"]), "size": m["size"],
		})
	default:
		writeJSON(w, 400, "action 需为 list 或 read", nil)
	}
}

func handleWfCommits(w http.ResponseWriter, r *http.Request) {
	b := reqBody(r)
	u := requireUser(w, r, b)
	if u == nil {
		return
	}
	sc := parseWfScope(w, r, b, u, true)
	if sc == nil {
		return
	}
	_, v, err := ghDo("GET", fmt.Sprintf("/repos/%s/commits?sha=%s&per_page=50", sc.Full, url.PathEscape(sc.Branch)), nil)
	if err != nil {
		ghErr(w, err)
		return
	}
	out := make([]map[string]interface{}, 0)
	for _, x := range ghSlice(v) {
		m := ghMap(x)
		cm := ghMap(m["commit"])
		msg := str(cm["message"])
		if i := strings.IndexByte(msg, '\n'); i > 0 {
			msg = msg[:i]
		}
		author := str(ghMap(cm["author"])["name"])
		date := str(ghMap(cm["author"])["date"])
		files := make([]string, 0)
		for _, f := range ghSlice(m["files"]) {
			files = append(files, str(ghMap(f)["filename"]))
		}
		out = append(out, map[string]interface{}{
			"sha": str(m["sha"]), "short_sha": shortSHA(str(m["sha"])),
			"message": msg, "author": author, "date": date,
			"url": str(m["html_url"]), "files": files,
		})
	}
	writeJSON(w, 200, "ok", map[string]interface{}{"commits": out, "branch": sc.Branch})
}

func handleWfSnapshot(w http.ResponseWriter, r *http.Request) {
	b := reqBody(r)
	u := requireUser(w, r, b)
	if u == nil {
		return
	}
	sc := parseWfScope(w, r, b, u, true)
	if sc == nil {
		return
	}
	switch str(b["action"]) {
	case "create":
		head, err := ensureBranch(sc)
		if err != nil {
			ghErr(w, err)
			return
		}
		name := str(b["name"])
		if name == "" {
			name = time.Now().Format("snapshot-20060102-150405")
		}
		note := str(b["note"])
		res, err := db.Exec(`INSERT INTO wf_snapshots (user_id,repo_full_name,branch,sha,name,note) VALUES (?,?,?,?,?,?)`,
			u.ID, sc.Full, sc.Branch, head, name, note)
		id, _ := res.LastInsertId()
		if err != nil {
			writeJSON(w, 500, "保存快照失败", nil)
			return
		}
		writeJSON(w, 200, "快照已创建", map[string]interface{}{
			"id": id, "name": name, "sha": head, "branch": sc.Branch,
			"repo": sc.Full, "note": note,
		})
	case "list":
		rows, err := db.Query(`SELECT id,name,sha,note,created_at FROM wf_snapshots
			WHERE user_id=? AND repo_full_name=? AND branch=? ORDER BY id DESC LIMIT 100`,
			u.ID, sc.Full, sc.Branch)
		if err != nil {
			writeJSON(w, 500, "查询快照失败", nil)
			return
		}
		defer rows.Close()
		out := make([]map[string]interface{}, 0)
		for rows.Next() {
			var id int
			var name, sha, note string
			var created time.Time
			if rows.Scan(&id, &name, &sha, &note, &created) == nil {
				out = append(out, map[string]interface{}{
					"id": id, "name": name, "sha": sha, "short_sha": shortSHA(sha),
					"note": note, "created_at": created.Format(time.RFC3339),
					"url": fmt.Sprintf("https://github.com/%s/commit/%s", sc.Full, sha),
				})
			}
		}
		writeJSON(w, 200, "ok", map[string]interface{}{"snapshots": out})
	case "restore":
		sha := str(b["sha"])
		if sha == "" {
			sha = str(b["snapshot_sha"])
		}
		if sha == "" {
			id := intv(b["id"])
			if id > 0 {
				_ = db.QueryRow(`SELECT sha FROM wf_snapshots WHERE id=? AND user_id=? AND repo_full_name=?`,
					id, u.ID, sc.Full).Scan(&sha)
			}
		}
		if sha == "" || len(sha) < 7 || len(sha) > 40 {
			writeJSON(w, 400, "缺少有效的快照 sha 或 id", nil)
			return
		}
		// 校验目标 commit 存在且属于本仓库
		_, cv, err := ghDo("GET", "/repos/"+sc.Full+"/git/commits/"+url.PathEscape(sha), nil)
		if err != nil {
			ghErr(w, err)
			return
		}
		target := str(ghMap(cv)["sha"])
		// 恢复前自动把当前 HEAD 存成快照，防止误操作丢历史
		cur, _ := ensureBranch(sc)
		if cur != "" && cur != target {
			_, _ = db.Exec(`INSERT INTO wf_snapshots (user_id,repo_full_name,branch,sha,name,note)
				VALUES (?,?,?,?,?,'恢复前自动备份')`, u.ID, sc.Full, sc.Branch, cur,
				"auto-before-restore-"+time.Now().Format("20060102-150405"))
		}
		_, _, err = ghDo("PATCH", fmt.Sprintf("/repos/%s/git/refs/heads/%s", sc.Full, url.PathEscape(sc.Branch)),
			map[string]interface{}{"sha": target, "force": true})
		if err != nil {
			ghErr(w, err)
			return
		}
		writeJSON(w, 200, "已恢复到快照", map[string]interface{}{
			"repo": sc.Full, "branch": sc.Branch, "restored_sha": target,
			"backup_sha": cur,
		})
	default:
		writeJSON(w, 400, "action 需为 create、list 或 restore", nil)
	}
}

func handleWfWorkflow(w http.ResponseWriter, r *http.Request) {
	b := reqBody(r)
	u := requireUser(w, r, b)
	if u == nil {
		return
	}
	sc := parseWfScope(w, r, b, u, true)
	if sc == nil {
		return
	}
	switch str(b["action"]) {
	case "list":
		_, v, err := ghDo("GET", "/repos/"+sc.Full+"/actions/workflows", nil)
		if err != nil {
			ghErr(w, err)
			return
		}
		out := make([]map[string]interface{}, 0)
		for _, x := range ghSlice(ghMap(v)["workflows"]) {
			m := ghMap(x)
			out = append(out, map[string]interface{}{
				"id": strconv.Itoa(intv(m["id"])), "name": m["name"], "path": m["path"],
				"state": m["state"],
			})
		}
		writeJSON(w, 200, "ok", map[string]interface{}{"workflows": out})
	case "dispatch":
		wid := str(b["workflow_id"])
		if wid == "" {
			_, v, err := ghDo("GET", "/repos/"+sc.Full+"/actions/workflows", nil)
			if err != nil {
				ghErr(w, err)
				return
			}
			ws := ghSlice(ghMap(v)["workflows"])
			if len(ws) == 0 {
				writeJSON(w, 404, "仓库没有工作流", nil)
				return
			}
			wid = strconv.Itoa(intv(ghMap(ws[0])["id"]))
		}
		// workflow_id 既接受数字 ID 也接受文件名（如 agentpad.yml）
		widPath := "/repos/" + sc.Full + "/actions/workflows/" + url.PathEscape(wid)
		if _, err := strconv.Atoi(wid); err != nil {
			// 文件名形式：先探一下确保存在
			if _, _, err := ghDo("GET", widPath, nil); err != nil {
				ghErr(w, err)
				return
			}
		}
		status, _, err := ghDoRaw("POST", widPath+"/dispatches",
			map[string]interface{}{"ref": sc.Branch})
		if err != nil || (status != 204 && status != 200 && status != 201) {
			if err == nil {
				err = fmt.Errorf("HTTP %d", status)
			}
			ghErr(w, err)
			return
		}
		writeJSON(w, 200, "已触发工作流", map[string]interface{}{
			"workflow_id": wid, "branch": sc.Branch,
			"runs_url": fmt.Sprintf("https://github.com/%s/actions/workflows/%s?query=branch%%3A%s", sc.Full, wid, sc.Branch),
		})
	case "runs":
		_, v, err := ghDo("GET", fmt.Sprintf("/repos/%s/actions/runs?branch=%s&per_page=20", sc.Full, url.PathEscape(sc.Branch)), nil)
		if err != nil {
			ghErr(w, err)
			return
		}
		out := make([]map[string]interface{}, 0)
		for _, x := range ghSlice(ghMap(v)["workflow_runs"]) {
			m := ghMap(x)
			out = append(out, map[string]interface{}{
				"id": m["id"], "name": m["name"], "status": m["status"],
				"conclusion": m["conclusion"], "head_sha": str(ghMap(m["head_commit"])["id"]),
				"html_url": m["html_url"], "created_at": m["created_at"],
			})
		}
		writeJSON(w, 200, "ok", map[string]interface{}{"runs": out})
	default:
		writeJSON(w, 400, "action 需为 list、dispatch 或 runs", nil)
	}
}
