#!/usr/bin/env python3
import json, os, subprocess, urllib.request

TOKEN = open('/root/.ws_gh_token').read().strip()
API = 'https://api.github.com/repos/vxggm/agent-platform'
PROXY = 'http://agentpad:t8Kq2mZp9L@38.147.186.70:8888'
TAG = 'v2.2.3'

def req(method, url, data=None):
    body = json.dumps(data).encode() if data is not None else None
    r = urllib.request.Request(url, data=body, method=method, headers={
        'Authorization': f'token {TOKEN}',
        'Accept': 'application/vnd.github+json',
        'Content-Type': 'application/json',
    })
    if method == 'POST' and 'uploads.github.com' not in url:
        # POST 到 api.github.com 走代理会 403，直连
        return urllib.request.urlopen(r, timeout=60)
    return urllib.request.urlopen(r, timeout=180)

# 1) 创建 release
try:
    rel = json.load(req('POST', f'{API}/releases', {
        'tag_name': TAG,
        'name': 'Cocoon AI 2.2.3 (123)',
        'body': 'IDE 三点菜单浮层改为从顶栏向下弹出并去掉黑遮罩；保留编译方案工具链编辑；关闭我的应用与完整预览；预览按当前编辑文件判定、选中横条加问 AI、加号浮层菜单、底栏返回聊天、文件菜单使用其他应用打开 chooser。\n\n官网：https://app.agentpad.ddns.ge',
        'draft': False,
        'prerelease': False,
    }))
except urllib.error.HTTPError as e:
    if e.code == 422:
        rel = json.load(req('GET', f'{API}/releases/tags/{TAG}'))
    else:
        raise
print('RELEASE', rel['id'], rel['html_url'])

# 2) 下载服务器产物到 /tmp/rel-assets
files = [
    'AgentPlatform-20261227-arm64-v8a.apk',
    'AgentPlatform-20261227-armeabi-v7a.apk',
    'AgentPlatform-20261227-x86_64.apk',
    'Workspace2-linux-x64.tar.gz',
    'Workspace2-linux-arm64.tar.gz',
    'Workspace2-windows-x64.zip',
    'Workspace2-windows-arm64.zip',
    'Workspace2-macos.zip',
    'SHA256SUMS-2.2.3.txt',
]
os.makedirs('/tmp/rel-assets', exist_ok=True)
for f in files:
    p = f'/tmp/rel-assets/{f}'
    subprocess.run(['curl', '-fsSL', '-o', p, f'https://app.agentpad.ddns.ge/downloads/{f}'], check=True)
    size = os.path.getsize(p)
    up = f'https://uploads.github.com/repos/vxggm/agent-platform/releases/{rel["id"]}/assets?name={f}'
    cmd = ['curl', '-fsSL', '-x', PROXY, '-H', f'Authorization: token {TOKEN}',
           '-H', 'Content-Type: application/octet-stream', '--data-binary', f'@{p}', up]
    out = subprocess.run(cmd, capture_output=True)
    if out.returncode != 0:
        print('UPLOAD FAIL', f, out.stderr.decode()[:300])
        continue
    a = json.loads(out.stdout)
    print('ASSET', f, size, a.get('browser_download_url'))
