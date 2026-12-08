package main

import (
	"database/sql"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const forumMaxAttach = 50 << 20

func humanSize(n int64) string {
	if n >= 1048576 {
		return fmt.Sprintf("%.1f MB", float64(n)/1048576)
	}
	if n >= 1024 {
		return fmt.Sprintf("%.1f KB", float64(n)/1024)
	}
	return fmt.Sprintf("%d B", n)
}

func runeSub(s string, n int) string {
	r := []rune(s)
	if len(r) > n {
		return string(r[:n])
	}
	return s
}

func handleForumList(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, 405, "仅支持 GET 请求", nil)
		return
	}
	scope := str(r.URL.Query().Get("scope"))
	if scope == "" {
		scope = "boards"
	}
	switch scope {
	case "boards":
		rows, err := db.Query(`SELECT b.id,b.name,b.description,b.icon,
			(SELECT COUNT(*) FROM forum_posts p WHERE p.board_id=b.id AND p.status=1) AS post_count
			FROM forum_boards b ORDER BY b.sort_order ASC,b.id ASC`)
		if err != nil {
			writeJSON(w, 500, "数据库错误", nil)
			return
		}
		defer rows.Close()
		list := []map[string]interface{}{}
		for rows.Next() {
			var id, pc int
			var name, desc, icon string
			_ = rows.Scan(&id, &name, &desc, &icon, &pc)
			list = append(list, map[string]interface{}{
				"id": id, "name": name, "description": desc, "icon": icon, "post_count": pc,
			})
		}
		writeJSON(w, 200, "成功", map[string]interface{}{"list": list})

	case "posts":
		bid, _ := strconv.Atoi(r.URL.Query().Get("board_id"))
		q := `SELECT p.id,p.board_id,p.title,p.content,p.reply_count,p.view_count,
			p.is_pinned,p.is_essence,p.created_at,p.attach_name,p.attach_size,
			u.username AS author,u.client_app AS author_app,IFNULL(u.avatar,'') AS author_avatar,b.name AS board_name
			FROM forum_posts p JOIN users u ON u.id=p.user_id JOIN forum_boards b ON b.id=p.board_id
			WHERE p.status=1`
		args := []interface{}{}
		if bid > 0 {
			q += " AND p.board_id=?"
			args = append(args, bid)
		}
		q += " ORDER BY p.is_pinned DESC,p.id DESC LIMIT 200"
		rows, err := db.Query(q, args...)
		if err != nil {
			writeJSON(w, 500, "数据库错误", nil)
			return
		}
		defer rows.Close()
		list := scanForumPosts(rows, true)
		writeJSON(w, 200, "成功", map[string]interface{}{"list": list})

	case "post":
		id, _ := strconv.Atoi(r.URL.Query().Get("id"))
		if id <= 0 {
			writeJSON(w, 400, "缺少帖子 ID", nil)
			return
		}
		_, _ = db.Exec("UPDATE forum_posts SET view_count=view_count+1 WHERE id=?", id)
		var pid, boardID, uid, rc, vc, pin, ess, asize int
		var title, content, created, aname, author, aapp, avatar, boardName string
		err := db.QueryRow(`SELECT p.id,p.board_id,p.title,p.content,p.reply_count,p.view_count,
			p.is_pinned,p.is_essence,p.created_at,p.user_id,p.attach_name,p.attach_size,
			u.username,u.client_app,IFNULL(u.avatar,''),b.name
			FROM forum_posts p JOIN users u ON u.id=p.user_id JOIN forum_boards b ON b.id=p.board_id
			WHERE p.id=? AND p.status=1 LIMIT 1`, id).Scan(
			&pid, &boardID, &title, &content, &rc, &vc, &pin, &ess, &created, &uid,
			&aname, &asize, &author, &aapp, &avatar, &boardName)
		if err == sql.ErrNoRows {
			writeJSON(w, 404, "帖子不存在或已删除", nil)
			return
		}
		post := map[string]interface{}{
			"id": pid, "board_id": boardID, "user_id": uid, "title": title, "content": content,
			"reply_count": rc, "view_count": vc, "is_pinned": pin, "is_essence": ess,
			"created_at": created, "attach_name": aname, "attach_size": asize,
			"author": author, "author_app": aapp, "author_avatar": avatar, "board_name": boardName,
		}
		if aname != "" {
			post["attach_size_text"] = humanSize(int64(asize))
		}
		// 回复
		rows, err := db.Query(`SELECT r.id,r.content,r.created_at,r.user_id,r.attach_name,r.attach_size,
			u.username,u.client_app,IFNULL(u.avatar,'')
			FROM forum_replies r JOIN users u ON u.id=r.user_id
			WHERE r.post_id=? AND r.status=1 ORDER BY r.id ASC LIMIT 500`, id)
		replies := []map[string]interface{}{}
		if err == nil {
			for rows.Next() {
				var rid, ruid, rsize int
				var rcontent, rcreated, raname, rauthor, rapp, ravatar string
				_ = rows.Scan(&rid, &rcontent, &rcreated, &ruid, &raname, &rsize, &rauthor, &rapp, &ravatar)
				m := map[string]interface{}{
					"id": rid, "content": rcontent, "created_at": rcreated, "user_id": ruid,
					"attach_name": raname, "attach_size": rsize,
					"author": rauthor, "author_app": rapp, "author_avatar": ravatar,
				}
				if raname != "" {
					m["attach_size_text"] = humanSize(int64(rsize))
				}
				replies = append(replies, m)
			}
			rows.Close()
		}
		writeJSON(w, 200, "成功", map[string]interface{}{"post": post, "replies": replies})

	case "me":
		// 一代用 query 传 token
		token := str(r.URL.Query().Get("token"))
		if token == "" {
			hdr := r.Header.Get("Authorization")
			if strings.HasPrefix(strings.ToLower(hdr), "bearer ") {
				token = strings.TrimSpace(hdr[7:])
			}
		}
		if token == "" {
			writeJSON(w, 401, "未登录", nil)
			return
		}
		var uid, role int
		var uname string
		err := db.QueryRow("SELECT id,username,IFNULL(forum_role,0) FROM users WHERE token=? AND (token_expire IS NULL OR token_expire>NOW()) LIMIT 1", token).
			Scan(&uid, &uname, &role)
		if err != nil {
			writeJSON(w, 401, "token 无效，请重新登录", nil)
			return
		}
		writeJSON(w, 200, "成功", map[string]interface{}{
			"user_id": uid, "username": uname, "forum_role": role,
		})
	default:
		writeJSON(w, 400, "未知 scope", nil)
	}
}

func scanForumPosts(rows *sql.Rows, truncate bool) []map[string]interface{} {
	list := []map[string]interface{}{}
	for rows.Next() {
		var id, boardID, rc, vc, pin, ess, asize int
		var title, content, created, aname, author, aapp, avatar, boardName string
		_ = rows.Scan(&id, &boardID, &title, &content, &rc, &vc, &pin, &ess, &created,
			&aname, &asize, &author, &aapp, &avatar, &boardName)
		m := map[string]interface{}{
			"id": id, "board_id": boardID, "title": title, "reply_count": rc, "view_count": vc,
			"is_pinned": pin, "is_essence": ess, "created_at": created,
			"attach_name": aname, "attach_size": asize,
			"author": author, "author_app": aapp, "author_avatar": avatar, "board_name": boardName,
		}
		if aname != "" {
			m["attach_size_text"] = humanSize(int64(asize))
		}
		if truncate {
			m["content"] = runeSub(content, 160)
		} else {
			m["content"] = content
		}
		list = append(list, m)
	}
	return list
}

func forumRoleOf(uid int) int {
	var r int
	if db.QueryRow("SELECT IFNULL(forum_role,0) FROM users WHERE id=? LIMIT 1", uid).Scan(&r) != nil {
		return 0
	}
	return r
}

func handleForumAction(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, 405, "仅支持 POST 请求", nil)
		return
	}
	body := reqBody(r)
	u := requireUser(w, r, body)
	if u == nil {
		return
	}
	uid := u.ID
	role := forumRoleOf(uid)
	action := str(body["action"])

	switch action {
	case "post", "reply":
		// 附件先处理（multipart）
		aname, apath, asize := "", "", 0
		if strings.Contains(r.Header.Get("Content-Type"), "multipart/form-data") {
			var err error
			aname, apath, asize, err = saveForumAttach(r, uid)
			if err != nil {
				writeJSON(w, 400, err.Error(), nil)
				return
			}
		}
		if action == "post" {
			bid := intv(body["board_id"])
			title := str(body["title"])
			content := str(body["content"])
			if bid <= 0 {
				writeJSON(w, 400, "请选择板块", nil)
				return
			}
			if title == "" || len([]rune(title)) > 120 {
				writeJSON(w, 400, "标题需为 1-120 字", nil)
				return
			}
			if content == "" || len([]rune(content)) > 20000 {
				writeJSON(w, 400, "内容需为 1-20000 字", nil)
				return
			}
			var dummy int
			if db.QueryRow("SELECT id FROM forum_boards WHERE id=? LIMIT 1", bid).Scan(&dummy) != nil {
				writeJSON(w, 404, "板块不存在", nil)
				return
			}
			res, err := db.Exec(`INSERT INTO forum_posts (board_id,user_id,title,content,attach_name,attach_path,attach_size)
				VALUES (?,?,?,?,?,?,?)`, bid, uid, title, content, aname, apath, asize)
			if err != nil {
				writeJSON(w, 500, "发布失败", nil)
				return
			}
			nid, _ := res.LastInsertId()
			writeJSON(w, 200, "发布成功", map[string]interface{}{"id": nid})
			return
		}
		// reply
		pid := intv(body["post_id"])
		content := str(body["content"])
		if pid <= 0 {
			writeJSON(w, 400, "缺少帖子 ID", nil)
			return
		}
		if content == "" || len([]rune(content)) > 5000 {
			writeJSON(w, 400, "回复需为 1-5000 字", nil)
			return
		}
		var dummy int
		if db.QueryRow("SELECT id FROM forum_posts WHERE id=? AND status=1 LIMIT 1", pid).Scan(&dummy) != nil {
			writeJSON(w, 404, "帖子不存在或已删除", nil)
			return
		}
		res, err := db.Exec(`INSERT INTO forum_replies (post_id,user_id,content,attach_name,attach_path,attach_size)
			VALUES (?,?,?,?,?,?)`, pid, uid, content, aname, apath, asize)
		if err != nil {
			writeJSON(w, 500, "回复失败", nil)
			return
		}
		rid, _ := res.LastInsertId()
		_, _ = db.Exec("UPDATE forum_posts SET reply_count=reply_count+1,updated_at=NOW() WHERE id=?", pid)
		writeJSON(w, 200, "回复成功", map[string]interface{}{"id": rid})

	case "delete_post":
		pid := intv(body["post_id"])
		var owner int
		if db.QueryRow("SELECT user_id FROM forum_posts WHERE id=? LIMIT 1", pid).Scan(&owner) != nil {
			writeJSON(w, 404, "帖子不存在", nil)
			return
		}
		if owner != uid && role < 1 {
			writeJSON(w, 403, "无权删除该帖", nil)
			return
		}
		_, _ = db.Exec("UPDATE forum_posts SET status=0 WHERE id=?", pid)
		writeJSON(w, 200, "已删除", nil)

	case "delete_reply":
		rid := intv(body["reply_id"])
		var owner, pid int
		if db.QueryRow("SELECT user_id,post_id FROM forum_replies WHERE id=? LIMIT 1", rid).Scan(&owner, &pid) != nil {
			writeJSON(w, 404, "回复不存在", nil)
			return
		}
		if owner != uid && role < 1 {
			writeJSON(w, 403, "无权删除该回复", nil)
			return
		}
		_, _ = db.Exec("UPDATE forum_replies SET status=0 WHERE id=?", rid)
		_, _ = db.Exec("UPDATE forum_posts SET reply_count=GREATEST(reply_count-1,0) WHERE id=?", pid)
		writeJSON(w, 200, "已删除", nil)

	case "pin", "essence":
		if role < 1 {
			writeJSON(w, 403, "需要版主权限", nil)
			return
		}
		pid := intv(body["post_id"])
		val := 0
		if intv(body["value"]) != 0 {
			val = 1
		}
		col := "is_pinned"
		if action == "essence" {
			col = "is_essence"
		}
		_, _ = db.Exec(fmt.Sprintf("UPDATE forum_posts SET %s=? WHERE id=?", col), val, pid)
		writeJSON(w, 200, "已更新", nil)

	default:
		writeJSON(w, 400, "未知操作", nil)
	}
}

func saveForumAttach(r *http.Request, uid int) (name, rel string, size int, err error) {
	f, hdr, e := r.FormFile("attach")
	if e != nil {
		return "", "", 0, nil // 无附件不是错误
	}
	defer f.Close()
	if hdr.Size <= 0 || hdr.Size > forumMaxAttach {
		return "", "", 0, fmt.Errorf("附件需在 50MB 以内")
	}
	dir := uploadRoot + "/forum"
	_ = os.MkdirAll(dir, 0755)
	orig := hdr.Filename
	ext := filepath.Ext(orig)
	if len(ext) > 12 {
		ext = ""
	}
	stored := fmt.Sprintf("%s_%d_%s%s", time.Now().Format("20060102"), uid, randToken()[:12], ext)
	rel = "forum/" + stored
	dst := filepath.Join(dir, stored)
	out, e := os.Create(dst)
	if e != nil {
		return "", "", 0, fmt.Errorf("附件保存失败")
	}
	_, e = io.Copy(out, io.LimitReader(f, forumMaxAttach+1))
	_ = out.Close()
	if e != nil {
		return "", "", 0, fmt.Errorf("附件保存失败")
	}
	return orig, rel, int(hdr.Size), nil
}

func handleForumDownload(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, 405, "仅支持 GET 请求", nil)
		return
	}
	id, _ := strconv.Atoi(r.URL.Query().Get("id"))
	kind := r.URL.Query().Get("kind")
	if id <= 0 {
		writeJSON(w, 400, "缺少附件 ID", nil)
		return
	}
	table := "forum_posts"
	if kind == "reply" {
		table = "forum_replies"
	}
	var aname, apath string
	err := db.QueryRow(fmt.Sprintf("SELECT IFNULL(attach_name,''),IFNULL(attach_path,'') FROM %s WHERE id=? AND status=1 LIMIT 1", table), id).Scan(&aname, &apath)
	if err != nil || apath == "" {
		writeJSON(w, 404, "附件不存在", nil)
		return
	}
	// 防穿越：只取 basename
	file := filepath.Join(uploadRoot, "forum", filepath.Base(apath))
	st, err := os.Stat(file)
	if err != nil || st.IsDir() {
		writeJSON(w, 404, "附件文件已丢失", nil)
		return
	}
	if aname == "" {
		aname = filepath.Base(file)
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Disposition", "attachment; filename*=UTF-8''"+urlEncode(aname))
	w.Header().Set("Content-Length", fmt.Sprint(st.Size()))
	w.Header().Set("X-Content-Type-Options", "nosniff")
	f, _ := os.Open(file)
	if f != nil {
		defer f.Close()
		_, _ = io.Copy(w, f)
	}
}

func urlEncode(s string) string {
	return strings.ReplaceAll(url.QueryEscape(s), "+", "%20")
}