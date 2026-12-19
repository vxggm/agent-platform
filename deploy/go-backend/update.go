// update.go — App 版本检测 / 更新公告（2026-12-19 二代 2.0）。
//
// 【接口】
//   GET /api/app_update.php?version=<当前版本>&code=<当前versionCode>&platform=android
//     → {code:200, data:{has_update, latest_version, latest_code, url, sha256, size,
//                        notes, force, published_at}}
//   GET /api/app_notice.php
//     → {code:200, data:{notices:[{id,title,content,created_at}]}}
//
// 【数据】MySQL 表 app_release（当前线上版本）与 app_notice（公告列表）。
//   改版本 = 改一行数据库，App 端立即生效，不用重发包。
package main

import (
	"database/sql"
	"log"
	"net/http"
	"time"
)

// Release 线上版本记录（app_release 表）
type Release struct {
	ID           int
	Platform     string
	Version      string
	VersionCode  int
	URL          string
	SHA256       string
	Size         int64
	Notes        string
	Force        bool
	Published    bool
	PublishedAt  sql.NullTime
}

func ensureUpdateSchema() {
	stmts := []string{
		`CREATE TABLE IF NOT EXISTS app_release (
			id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
			platform VARCHAR(20) NOT NULL DEFAULT 'android',
			version VARCHAR(30) NOT NULL,
			version_code INT NOT NULL DEFAULT 0,
			url VARCHAR(500) NOT NULL DEFAULT '',
			sha256 VARCHAR(80) NOT NULL DEFAULT '',
			size BIGINT NOT NULL DEFAULT 0,
			notes TEXT NOT NULL,
			force_update TINYINT NOT NULL DEFAULT 0,
			published TINYINT NOT NULL DEFAULT 1,
			published_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
			UNIQUE KEY uk_platform_code (platform, version_code)
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4`,
		`CREATE TABLE IF NOT EXISTS app_notice (
			id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
			title VARCHAR(120) NOT NULL,
			content TEXT NOT NULL,
			enabled TINYINT NOT NULL DEFAULT 1,
			created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4`,
	}
	for _, s := range stmts {
		if _, err := db.Exec(s); err != nil {
			log.Printf("ensureUpdateSchema: %v", err)
		}
	}
}

// handleAppUpdate 版本检测：给客户端返回最新版本信息。
func handleAppUpdate(w http.ResponseWriter, r *http.Request) {
	platform := str(reqBody(r)["platform"])
	if platform == "" {
		platform = "android"
	}
	var rel Release
	err := db.QueryRow(`SELECT id, platform, version, version_code, url, sha256, size, notes, force_update, published, published_at
		FROM app_release WHERE platform=? AND published=1 ORDER BY version_code DESC LIMIT 1`, platform).
		Scan(&rel.ID, &rel.Platform, &rel.Version, &rel.VersionCode, &rel.URL, &rel.SHA256,
			&rel.Size, &rel.Notes, &rel.Force, &rel.Published, &rel.PublishedAt)
	if err == sql.ErrNoRows {
		writeJSON(w, 200, "暂无发布记录", map[string]interface{}{
			"has_update": false,
		})
		return
	}
	if err != nil {
		writeJSON(w, 500, "查询版本失败", nil)
		return
	}
	curCode := intv(reqBody(r)["code"])
	hasUpdate := rel.VersionCode > curCode
	publishedAt := ""
	if rel.PublishedAt.Valid {
		publishedAt = rel.PublishedAt.Time.Format(time.RFC3339)
	}
	writeJSON(w, 200, "ok", map[string]interface{}{
		"has_update":     hasUpdate,
		"latest_version": rel.Version,
		"latest_code":    rel.VersionCode,
		"url":            rel.URL,
		"sha256":         rel.SHA256,
		"size":           rel.Size,
		"notes":          rel.Notes,
		"force":          rel.Force,
		"published_at":   publishedAt,
	})
}

// handleAppNotice 更新公告列表。
func handleAppNotice(w http.ResponseWriter, r *http.Request) {
	rows, err := db.Query(`SELECT id, title, content, created_at FROM app_notice
		WHERE enabled=1 ORDER BY id DESC LIMIT 20`)
	if err != nil {
		writeJSON(w, 500, "查询公告失败", nil)
		return
	}
	defer rows.Close()
	out := make([]map[string]interface{}, 0)
	for rows.Next() {
		var id int
		var title, content string
		var created time.Time
		if err := rows.Scan(&id, &title, &content, &created); err != nil {
			continue
		}
		out = append(out, map[string]interface{}{
			"id":         id,
			"title":      title,
			"content":    content,
			"created_at": created.Format("2006-01-02"),
		})
	}
	writeJSON(w, 200, "ok", map[string]interface{}{"notices": out})
}
