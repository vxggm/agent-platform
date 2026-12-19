#!/usr/bin/env python3
"""一次性汉化本地 third_party/browser_webview 的全部 UI 字符串。
对所有 lib/**/*.dart 做精确带引号替换，长串在前避免子串误伤。
"""
import glob
import os

ROOT = "/storage/emulated/0/二代AgentPlatform-Flutter/third_party/browser_webview/lib"
# 长串优先
PAIRS = [
    ("Request desktop version of websites", "请求网站的桌面版本"),
    ("Unknown file", "未知文件"),
    ("Reader Mode", "阅读模式"),
    ("No Title", "无标题"),
    ("Do you want to download this file?", "是否下载此文件？"),
    ("Open in browser", "在浏览器中打开"),
    ("Connection is not secure", "连接不安全"),
    ("Browser Customization", "浏览器自定义"),
    ("Link copied to clipboard", "链接已复制到剪贴板"),
    ("Desktop mode enabled", "已启用桌面模式"),
    ("Mobile mode enabled", "已启用移动模式"),
    ("Clear browsing data", "清除浏览数据"),
    ("Enter URL or search", "输入网址或搜索"),
    ("Toggle Reader Mode", "切换阅读模式"),
    ("Connection is secure", "连接安全"),
    ("Reader Browser", "阅读模式浏览器"),
    ("Tabbed Browser", "多标签浏览器"),
    ("Desktop site", "桌面版网站"),
    ("Mobile site", "移动版网站"),
    ("Desktop mode", "桌面模式"),
    ("Find in page", "页内查找"),
    ("Copy link", "复制链接"),
    ("No history", "暂无历史记录"),
    ("Theme Color", "主题颜色"),
    ("Download File", "下载文件"),
    ("Cache cleared", "缓存已清除"),
    ("Browser Settings", "浏览器设置"),
    ("New Tab", "新建标签"),
    ("JavaScript", "JavaScript"),
    ("Text size", "文字大小"),
    ("History", "历史记录"),
    ("Settings", "设置"),
    ("Tabs", "标签页"),
    ("Share", "分享"),
    ("Cancel", "取消"),
    ("Normal", "标准"),
    ("Download", "下载"),
    ("Browser", "浏览器"),
    ("Clear", "清除"),
    ("Done", "完成"),
]


def main() -> None:
    files = glob.glob(os.path.join(ROOT, "**", "*.dart"), recursive=True)
    for path in files:
        s = open(path, encoding="utf-8").read()
        before = s
        for en, zh in PAIRS:
            s = s.replace("'%s'" % en, "'%s'" % zh)
            s = s.replace('"%s"' % en, '"%s"' % zh)
        if s != before:
            open(path, "w", encoding="utf-8").write(s)
            print("ZH", os.path.relpath(path, ROOT))
    print("TOTAL_FILES", len(files))


if __name__ == "__main__":
    main()