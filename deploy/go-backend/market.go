package main

import (
	"archive/zip"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	buildSecret   = "agentpad-build-secret-v1"
	buildTTL      = 86400
	pluginMaxSize = 20 << 20
	appMaxSize    = 30 << 20
)

func humanSize2(b int64) string {
	if b >= 1048576 {
		return fmt.Sprintf("%.2f MB", float64(b)/1048576)
	}
	if b >= 1024 {
		return fmt.Sprintf("%.1f KB", float64(b)/1024)
	}
	return fmt.Sprintf("%d B", b)
}

func marketUploadDir() string {
	_ = os.MkdirAll(uploadRoot, 0755)
	return uploadRoot
}

func notify(uid int, title, body string) {
	_, _ = db.Exec("INSERT INTO notifications (user_id,title,body) VALUES (?,?,?)", uid, title, body)
}

// verifyBuildToken 解 APK 读 assets/agentpad_build.json，HMAC-SHA256 验签
func verifyBuildToken(path string) (map[string]interface{}, error) {
	zr, err := zip.OpenReader(path)
	if err != nil {
		return nil, fmt.Errorf("APK 文件无法解析")
	}
	defer zr.Close()
	for _, f := range zr.File {
		if f.Name != "assets/agentpad_build.json" {
			continue
		}
		rc, err := f.Open()
		if err != nil {
			return nil, fmt.Errorf("读取构建凭证失败")
		}
		raw, _ := io.ReadAll(io.LimitReader(rc, 1<<20))
		rc.Close()
		var d map[string]interface{}
		if json.Unmarshal(raw, &d) != nil {
			return nil, fmt.Errorf("构建凭证格式错误")
		}
		app, _ := d["app"].(string)
		tm, _ := d["time"].(string)
		sig, _ := d["sig"].(string)
		if app == "" || tm == "" || sig == "" {
			return nil, fmt.Errorf("构建凭证格式错误")
		}
		mac := hmac.New(sha256.New, []byte(buildSecret))
		_, _ = mac.Write([]byte(app + "|" + tm))
		expect := hex.EncodeToString(mac.Sum(nil))
		if !hmac.Equal([]byte(expect), []byte(sig)) {
			return nil, fmt.Errorf("构建凭证签名无效")
		}
		var ts int64
		_, _ = fmt.Sscan(tm, &ts)
		if time.Now().Unix()-ts > buildTTL {
			return nil, fmt.Errorf("构建凭证已过期（超过 24 小时），请重新构建后再上传")
		}
		return d, nil
	}
	return nil, fmt.Errorf("未检测到 AgentPad 构建凭证：仅支持本应用内 AI 构建的 APK")
}

// verifyPlugin 解 zip 读 manifest.json，校验 format=agentpad-plugin
func verifyPlugin(path string) (map[string]interface{}, error) {
	zr, err := zip.OpenReader(path)
	if err != nil {
		return nil, fmt.Errorf("插件包无法解析（不是有效 zip）")
	}
	defer zr.Close()
	for _, f := range zr.File {
		if f.Name != "manifest.json" {
			continue
		}
		rc, _ := f.Open()
		raw, _ := io.ReadAll(io.LimitReader(rc, 1<<20))
		rc.Close()
		var d map[string]interface{}
		if json.Unmarshal(raw, &d) != nil {
			return nil, fmt.Errorf("manifest.json 不是合法 JSON")
		}
		if fmt.Sprint(d["format"]) != "agentpad-plugin" {
			return nil, fmt.Errorf("manifest.json 缺少 format=agentpad-plugin")
		}
		if str(d["id"]) == "" {
			return nil, fmt.Errorf("manifest.json 缺少 id")
		}
		return d, nil
	}
	return nil, fmt.Errorf("插件包缺少 manifest.json")
}

func handleMarketList(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, 405, "仅支持 GET 请求", nil)
		return
	}
	scope := str(r.URL.Query().Get("scope"))
	if scope == "" {
		scope = "market"
	}
	switch scope {
	case "market", "plugins":
		kind := "app"
		if scope == "plugins" {
			kind = "plugin"
		}
		rows, err := db.Query(`SELECT a.id,a.app_name,a.description,a.images,a.apk_size,a.downloads,a.created_at,a.kind,
			IFNULL(u.username,'') AS author FROM apps a LEFT JOIN users u ON u.id=a.user_id
			WHERE a.status=1 AND a.kind=? ORDER BY a.reviewed_at DESC LIMIT 100`, kind)
		if err != nil {
			writeJSON(w, 500, "数据库错误", nil)
			return
		}
		defer rows.Close()
		list := []map[string]interface{}{}
		for rows.Next() {
			var id, size, dl int
			var name, desc, images, created, kindV, author string
			_ = rows.Scan(&id, &name, &desc, &images, &size, &dl, &created, &kindV, &author)
			imgs := []string{}
			if images != "" {
				for _, p := range strings.Split(images, ",") {
					if p != "" {
						imgs = append(imgs, "/api/uploads/"+p)
					}
				}
			}
			list = append(list, map[string]interface{}{
				"id": id, "app_name": name, "name": name, "description": desc,
				"images": imgs, "apk_size": size, "downloads": dl, "created_at": created,
				"kind": kindV, "author": author,
			})
		}
		writeJSON(w, 200, "成功", map[string]interface{}{"list": list})

	case "mine":
		u := requireUser(w, r, map[string]interface{}{"token": r.URL.Query().Get("token")})
		if u == nil {
			return
		}
		rows, err := db.Query(`SELECT id,app_name,description,images,apk_size,status,IFNULL(review_note,''),downloads,created_at,kind
			FROM apps WHERE user_id=? ORDER BY id DESC LIMIT 100`, u.ID)
		if err != nil {
			writeJSON(w, 500, "数据库错误", nil)
			return
		}
		defer rows.Close()
		list := []map[string]interface{}{}
		for rows.Next() {
			var id, size, status, dl int
			var name, desc, images, note, created, kind string
			_ = rows.Scan(&id, &name, &desc, &images, &size, &status, &note, &dl, &created, &kind)
			imgs := []string{}
			if images != "" {
				for _, p := range strings.Split(images, ",") {
					if p != "" {
						imgs = append(imgs, "/api/uploads/"+p)
					}
				}
			}
			list = append(list, map[string]interface{}{
				"id": id, "app_name": name, "description": desc, "images": imgs,
				"apk_size": size, "status": status, "review_note": note,
				"downloads": dl, "created_at": created, "kind": kind,
			})
		}
		writeJSON(w, 200, "成功", map[string]interface{}{"list": list})

	case "noti":
		u := requireUser(w, r, map[string]interface{}{"token": r.URL.Query().Get("token")})
		if u == nil {
			return
		}
		rows, err := db.Query(`SELECT id,title,body,is_read,created_at FROM notifications WHERE user_id=? ORDER BY id DESC LIMIT 100`, u.ID)
		if err != nil {
			writeJSON(w, 500, "数据库错误", nil)
			return
		}
		defer rows.Close()
		list := []map[string]interface{}{}
		for rows.Next() {
			var id, read int
			var title, body, created string
			_ = rows.Scan(&id, &title, &body, &read, &created)
			list = append(list, map[string]interface{}{
				"id": id, "title": title, "body": body, "is_read": read, "created_at": created,
			})
		}
		rows.Close()
		if r.URL.Query().Get("read") == "1" {
			_, _ = db.Exec("UPDATE notifications SET is_read=1 WHERE user_id=?", u.ID)
		}
		writeJSON(w, 200, "成功", map[string]interface{}{"list": list})

	default:
		if idStr := r.URL.Query().Get("id"); idStr != "" {
			id, _ := strconvAtoi(idStr)
			var appID, size, dl int
			var name, desc, images, created, kind, author string
			err := db.QueryRow(`SELECT a.id,a.app_name,a.description,a.images,a.apk_size,a.downloads,a.created_at,a.kind,
				IFNULL(u.username,'') FROM apps a LEFT JOIN users u ON u.id=a.user_id
				WHERE a.id=? AND a.status=1 LIMIT 1`, id).Scan(&appID, &name, &desc, &images, &size, &dl, &created, &kind, &author)
			if err != nil {
				writeJSON(w, 404, "应用不存在或未上架", nil)
				return
			}
			imgs := []string{}
			if images != "" {
				for _, p := range strings.Split(images, ",") {
					if p != "" {
						imgs = append(imgs, "/api/uploads/"+p)
					}
				}
			}
			writeJSON(w, 200, "成功", map[string]interface{}{
				"id": appID, "app_name": name, "name": name, "description": desc,
				"images": imgs, "apk_size": size, "downloads": dl, "created_at": created,
				"kind": kind, "author": author,
			})
			return
		}
		writeJSON(w, 400, "未知 scope", nil)
	}
}

func handleMarketSubmit(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, "仅支持 POST 请求", nil)
		return
	}
	body := reqBody(r)
	u := requireUser(w, r, body)
	if u == nil {
		return
	}
	_ = r.ParseMultipartForm(30 << 20)
	kind := str(r.FormValue("kind"))
	if kind == "" {
		kind = "app"
	}
	if kind == "plugin" {
		submitPluginGo(w, r, u)
		return
	}
	// app
	name := str(r.FormValue("app_name"))
	desc := str(r.FormValue("description"))
	if name == "" || len([]rune(name)) > 60 {
		writeJSON(w, 400, "应用名需为 1-60 字", nil)
		return
	}
	if desc == "" || len([]rune(desc)) > 2000 {
		writeJSON(w, 400, "简介需为 1-2000 字", nil)
		return
	}
	f, hdr, err := r.FormFile("apk")
	if err != nil {
		writeJSON(w, 400, "APK 文件缺失或上传失败", nil)
		return
	}
	defer f.Close()
	if hdr.Size > appMaxSize {
		writeJSON(w, 400, "APK 不能超过 30MB", nil)
		return
	}
	if !strings.EqualFold(filepath.Ext(hdr.Filename), ".apk") {
		writeJSON(w, 400, "只能上传 .apk 文件", nil)
		return
	}
	// 落临时文件验签
	tmp := filepath.Join(os.TempDir(), "a2_"+randToken()+".apk")
	if !copyToFile(f, tmp) {
		writeJSON(w, 500, "保存失败", nil)
		return
	}
	defer os.Remove(tmp)
	td, err := verifyBuildToken(tmp)
	if err != nil {
		writeJSON(w, 403, err.Error(), nil)
		return
	}
	imgs := saveMarketImages(r, u.ID, false)
	apkName := fmt.Sprintf("app_%d_%d.apk", u.ID, time.Now().Unix())
	if !moveFile(tmp, filepath.Join(marketUploadDir(), apkName)) {
		writeJSON(w, 500, "APK 保存失败", nil)
		return
	}
	buildTime := intv(td["time"])
	_, _ = db.Exec(`INSERT INTO apps (user_id,app_name,description,images,apk_path,apk_size,build_time,kind)
		VALUES (?,?,?,?,?,?,?,'app')`, u.ID, name, desc, imgs, apkName, hdr.Size, buildTime)
	notify(u.ID, "应用已提交", "「"+name+"」已提交审核，审核结果将通过通知告知。")
	writeJSON(w, 200, "提交成功，等待审核", map[string]interface{}{"app_name": name})
}

func submitPluginGo(w http.ResponseWriter, r *http.Request, u *User) {
	name := str(r.FormValue("plugin_name"))
	if name == "" {
		name = str(r.FormValue("app_name"))
	}
	desc := str(r.FormValue("description"))
	if name == "" || len([]rune(name)) > 60 {
		writeJSON(w, 400, "插件名需为 1-60 字", nil)
		return
	}
	if desc == "" || len([]rune(desc)) > 2000 {
		writeJSON(w, 400, "简介需为 1-2000 字", nil)
		return
	}
	f, hdr, err := r.FormFile("plugin")
	if err != nil {
		f, hdr, err = r.FormFile("apk")
	}
	if err != nil {
		writeJSON(w, 400, "插件包缺失或上传失败", nil)
		return
	}
	defer f.Close()
	if hdr.Size > pluginMaxSize {
		writeJSON(w, 400, "插件包不能超过 20MB", nil)
		return
	}
	tmp := filepath.Join(os.TempDir(), "pl_"+randToken()+".zip")
	if !copyToFile(f, tmp) {
		writeJSON(w, 500, "保存失败", nil)
		return
	}
	defer os.Remove(tmp)
	manifest, err := verifyPlugin(tmp)
	if err != nil {
		writeJSON(w, 403, err.Error(), nil)
		return
	}
	imgs := saveMarketImages(r, u.ID, true)
	pkgName := fmt.Sprintf("plugin_%d_%d.plugin", u.ID, time.Now().Unix())
	if !moveFile(tmp, filepath.Join(marketUploadDir(), pkgName)) {
		writeJSON(w, 500, "插件包保存失败", nil)
		return
	}
	_, _ = db.Exec(`INSERT INTO apps (user_id,app_name,description,images,apk_path,apk_size,build_time,kind,status,reviewed_at)
		VALUES (?,?,?,?,?,?,?,'plugin',1,NOW())`, u.ID, name, desc, imgs, pkgName, hdr.Size, time.Now().Unix())
	notify(u.ID, "插件已上架", "「"+name+"」已发布，现在可以在插件市场直接下载。")
	writeJSON(w, 200, "插件已上架（免审核）", map[string]interface{}{
		"plugin_name": name, "plugin_id": str(manifest["id"]),
	})
}

func handleMarketManage(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, "仅支持 POST 请求", nil)
		return
	}
	body := reqBody(r)
	u := requireUser(w, r, body)
	if u == nil {
		return
	}
	appID := intv(body["app_id"])
	action := str(body["action"])
	if appID <= 0 {
		writeJSON(w, 400, "缺少 app_id", nil)
		return
	}
	var name, apkPath, kind string
	var status int
	err := db.QueryRow(`SELECT app_name,status,IFNULL(apk_path,''),IFNULL(kind,'app') FROM apps WHERE id=? AND user_id=? LIMIT 1`, appID, u.ID).
		Scan(&name, &status, &apkPath, &kind)
	if err != nil {
		writeJSON(w, 404, "应用不存在或不属于当前账号", nil)
		return
	}
	if action == "unpublish" {
		if status == 9 {
			writeJSON(w, 200, "已处于下架状态", nil)
			return
		}
		_, _ = db.Exec("UPDATE apps SET status=9,review_note='开发者自行下架',reviewed_at=NOW() WHERE id=?", appID)
		notify(u.ID, "应用已下架", "「"+name+"」已由你自行下架，市场不再展示。")
		writeJSON(w, 200, "已下架", nil)
		return
	}
	if action == "republish" {
		if status != 9 && status != 2 {
			writeJSON(w, 400, "仅已下架或已拒绝的应用可重新提交", nil)
			return
		}
		_, _ = db.Exec("UPDATE apps SET status=0,review_note='',reviewed_at=NULL WHERE id=?", appID)
		notify(u.ID, "应用已重新提交", "「"+name+"」已重新提交审核。")
		writeJSON(w, 200, "已重新提交审核", nil)
		return
	}
	if action == "update" {
		// 简化：只更新文字信息（APK 换包走 AI publish 重新上传）
		newName := str(body["app_name"])
		if newName == "" {
			newName = str(body["plugin_name"])
		}
		if newName == "" {
			newName = name
		}
		desc := str(body["description"])
		if len([]rune(newName)) > 60 || len([]rune(desc)) > 2000 {
			writeJSON(w, 400, "名称或简介过长", nil)
			return
		}
		_, _ = db.Exec("UPDATE apps SET app_name=?,description=?,status=0,review_note='',reviewed_at=NULL WHERE id=?", newName, desc, appID)
		notify(u.ID, "应用已更新", "「"+newName+"」信息已更新，等待审核。")
		writeJSON(w, 200, "更新成功，等待审核", nil)
		return
	}
	writeJSON(w, 400, "未知 action", nil)
}

func handleMarketDownload(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, 405, "仅支持 GET 请求", nil)
		return
	}
	id, _ := strconvAtoi(str(r.URL.Query().Get("id")))
	if id <= 0 {
		writeJSON(w, 400, "缺少 id", nil)
		return
	}
	var apkPath, appName, kind string
	var size int
	err := db.QueryRow("SELECT IFNULL(apk_path,''),apk_size,IFNULL(kind,'app'),app_name FROM apps WHERE id=? AND status=1 LIMIT 1", id).
		Scan(&apkPath, &size, &kind, &appName)
	if err != nil || apkPath == "" {
		writeJSON(w, 404, "应用不存在或未上架", nil)
		return
	}
	file := filepath.Join(marketUploadDir(), filepath.Base(apkPath))
	st, err := os.Stat(file)
	if err != nil {
		writeJSON(w, 404, "文件丢失", nil)
		return
	}
	_, _ = db.Exec("UPDATE apps SET downloads=downloads+1 WHERE id=?", id)
	if kind == "plugin" {
		dn := strings.Map(func(r rune) rune {
			if r == '_' || r == '-' || (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r >= 0x4e00 {
				return r
			}
			return '_'
		}, appName)
		w.Header().Set("Content-Type", "application/zip")
		w.Header().Set("Content-Disposition", "attachment; filename*=UTF-8''"+urlEncode(dn+".apk-plugin"))
	} else {
		w.Header().Set("Content-Type", "application/vnd.android.package-archive")
		w.Header().Set("Content-Disposition", "attachment; filename="+filepath.Base(file))
	}
	w.Header().Set("Content-Length", fmt.Sprint(st.Size()))
	w.Header().Set("X-Content-Type-Options", "nosniff")
	f, _ := os.Open(file)
	if f != nil {
		defer f.Close()
		_, _ = io.Copy(w, f)
	}
}

// ---- 工具 ----
func copyToFile(src io.Reader, dst string) bool {
	out, err := os.Create(dst)
	if err != nil {
		return false
	}
	defer out.Close()
	_, err = io.Copy(out, io.LimitReader(src, 30<<20))
	return err == nil
}

func moveFile(src, dst string) bool {
	if err := os.Rename(src, dst); err == nil {
		return true
	}
	in, err := os.Open(src)
	if err != nil {
		return false
	}
	defer in.Close()
	out, err := os.Create(dst)
	if err != nil {
		return false
	}
	defer out.Close()
	_, err = io.Copy(out, in)
	_ = os.Remove(src)
	return err == nil
}

func saveMarketImages(r *http.Request, uid int, plugin bool) string {
	paths := []string{}
	for i := 0; i < 4; i++ {
		f, hdr, err := r.FormFile(fmt.Sprintf("images[%d]", i))
		if err != nil {
			// 也兼容字段名 images
			if i == 0 {
				f, hdr, err = r.FormFile("images")
			}
			if err != nil {
				continue
			}
		}
		if hdr.Size > 2<<20 {
			f.Close()
			continue
		}
		ext := strings.ToLower(filepath.Ext(hdr.Filename))
		if ext != ".jpg" && ext != ".jpeg" && ext != ".png" && ext != ".webp" {
			f.Close()
			continue
		}
		prefix := "img_"
		if plugin {
			prefix = "pimg_"
		}
		name := fmt.Sprintf("%s%d_%d_%d%s", prefix, uid, time.Now().Unix(), i, ext)
		out, err := os.Create(filepath.Join(marketUploadDir(), name))
		if err == nil {
			_, _ = io.Copy(out, io.LimitReader(f, 2<<20))
			out.Close()
			paths = append(paths, name)
		}
		f.Close()
	}
	return strings.Join(paths, ",")
}

func strconvAtoi(s string) (int, error) {
	n := 0
	_, err := fmt.Sscan(s, &n)
	return n, err
}