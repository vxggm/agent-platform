package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

// handleAvatarUpload — 头像上传（静态 + 动图 gif/webp 原样保存）
func handleAvatarUpload(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, "仅支持 POST", nil)
		return
	}
	body := reqBody(r) // token 可能走 body，但 multipart 时这里读不到文件
	u := requireUser(w, r, body)
	if u == nil {
		return
	}
	if err := r.ParseMultipartForm(5 << 20); err != nil {
		writeJSON(w, 400, "请求体过大或格式错误", nil)
		return
	}
	f, hdr, err := r.FormFile("avatar")
	if err != nil {
		writeJSON(w, 400, "缺少 avatar 文件字段", nil)
		return
	}
	defer f.Close()
	if hdr.Size <= 0 || hdr.Size > 5<<20 {
		writeJSON(w, 400, "头像大小需在 5MB 以内", nil)
		return
	}
	data, err := io.ReadAll(io.LimitReader(f, 5<<20+1))
	if err != nil || len(data) == 0 {
		writeJSON(w, 400, "读取头像失败", nil)
		return
	}
	// 用真实字节前 12 字节判类型（不信扩展名/Content-Type），GIF/WebP 动图原样存
	ext := detectImageExt(data)
	if ext == "" {
		writeJSON(w, 400, "仅支持 JPG / PNG / GIF / WebP 图片", nil)
		return
	}
	dir := uploadRoot + "/avatars"
	_ = os.MkdirAll(dir, 0755)
	// 清旧头像（所有扩展名）
	matches, _ := filepath.Glob(fmt.Sprintf("%s/%d.*", dir, u.ID))
	for _, m := range matches {
		_ = os.Remove(m)
	}
	fname := fmt.Sprintf("%d.%s", u.ID, ext)
	if err = os.WriteFile(filepath.Join(dir, fname), data, 0644); err != nil {
		writeJSON(w, 500, "保存头像失败", nil)
		return
	}
	rel := "/api/uploads/avatars/" + fname
	_, _ = db.Exec("UPDATE users SET avatar=? WHERE id=?", rel, u.ID)
	writeJSON(w, 200, "头像已更新", map[string]interface{}{"avatar": rel})
}

// detectImageExt 按魔数判图片类型（动图 gif/webp 保留原字节）
func detectImageExt(b []byte) string {
	if len(b) >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF {
		return "jpg"
	}
	if len(b) >= 8 && string(b[:8]) == "\x89PNG\r\n\x1a\n" {
		return "png"
	}
	if len(b) >= 6 && (string(b[:6]) == "GIF87a" || string(b[:6]) == "GIF89a") {
		return "gif"
	}
	if len(b) >= 12 && string(b[:4]) == "RIFF" && string(b[8:12]) == "WEBP" {
		return "webp"
	}
	return ""
}

// handleClientInfo — 二代客户端能力参数上报/查询（GET 读 / POST 写）
func handleClientInfo(w http.ResponseWriter, r *http.Request) {
	body := reqBody(r)
	u := requireUser(w, r, body)
	if u == nil {
		return
	}
	if r.Method == http.MethodPost {
		allow := map[string]bool{
			"avatar": true, "animated_avatar": true, "memory": true,
			"multi_terminal": true, "mcp": true, "markdown_rust": true,
		}
		caps := []string{}
		if raw, ok := body["capabilities"].([]interface{}); ok {
			for _, v := range raw {
				s := str(v)
				if allow[s] {
					caps = append(caps, s)
				}
			}
		}
		info := map[string]interface{}{
			"client":       cut(str(body["client"]), 40),
			"version":      cut(str(body["version"]), 40),
			"platform":     cut(str(body["platform"]), 20),
			"capabilities": caps,
			"updated_at":   time.Now().Format(time.RFC3339),
		}
		raw, _ := json.Marshal(info)
		_, _ = db.Exec("UPDATE users SET client_info=? WHERE id=?", string(raw), u.ID)
		if info["client"] == "workspace2" {
			_, _ = db.Exec("UPDATE users SET client_app='workspace2' WHERE id=?", u.ID)
		}
		writeJSON(w, 200, "能力参数已上报", map[string]interface{}{"client_info": info})
		return
	}
	if r.Method == http.MethodGet {
		var ci interface{}
		if u.ClientInfo.Valid && u.ClientInfo.String != "" {
			_ = json.Unmarshal([]byte(u.ClientInfo.String), &ci)
		}
		writeJSON(w, 200, "成功", map[string]interface{}{
			"client_info": ci, "client_app": u.ClientApp,
		})
		return
	}
	writeJSON(w, 405, "仅支持 GET / POST", nil)
}

func cut(s string, n int) string {
	r := []rune(s)
	if len(r) > n {
		return string(r[:n])
	}
	return s
}