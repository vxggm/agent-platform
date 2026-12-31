#!/usr/bin/env python3
import json, os, subprocess

TOKEN = open('/root/.ws_gh_token').read().strip()
REL_ID = 499527949
PROXY = 'http://agentpad:t8Kq2mZp9L@38.147.186.70:8888'
DL = 'https://app.agentpad.ddns.ge/downloads/'

# 从服务器下载清单 + 本地 git archive 源码包
files = [
    ('Workspace2-linux-x64.tar.gz', f'{DL}Workspace2-linux-x64.tar.gz'),
    ('Workspace2-linux-arm64.tar.gz', f'{DL}Workspace2-linux-arm64.tar.gz'),
    ('Workspace2-windows-x64.zip', f'{DL}Workspace2-windows-x64.zip'),
    ('Workspace2-windows-arm64.zip', f'{DL}Workspace2-windows-arm64.zip'),
    ('Workspace2-macos.zip', f'{DL}Workspace2-macos.zip'),
    ('SHA256SUMS-2.2.3.txt', f'{DL}SHA256SUMS-2.2.3.txt'),
    ('agent-platform-2.2.3-source.tar.gz', 'LOCAL:/tmp/agent-platform-2.2.3-source.tar.gz'),
]
os.makedirs('/tmp/rel-assets', exist_ok=True)
for name, src in files:
    p = f'/tmp/rel-assets/{name}'
    if src.startswith('LOCAL:') or os.path.isfile(p):
        if src.startswith('LOCAL:'):
            p = src[6:]
    else:
        subprocess.run(['curl', '-fsSL', '--retry', '3', '--retry-all-errors', '-o', p, src], check=True)
    size = os.path.getsize(p)
    up = f'https://uploads.github.com/repos/vxggm/agent-platform/releases/{REL_ID}/assets?name={name}'
    cmd = ['curl', '-fsSL', '--retry', '2', '-x', PROXY,
           '-H', f'Authorization: token {TOKEN}',
           '-H', 'Content-Type: application/octet-stream',
           '--data-binary', f'@{p}', up]
    out = subprocess.run(cmd, capture_output=True)
    if out.returncode != 0:
        print('FAIL', name, out.stderr.decode()[:300], flush=True)
        continue
    a = json.loads(out.stdout)
    print('OK', name, size, a.get('browser_download_url'), flush=True)