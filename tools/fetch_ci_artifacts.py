#!/usr/bin/env python3
"""把指定 GitHub Actions run 的全部 artifact 下载到服务器本地目录。
用法：python3 fetch_ci_artifacts.py <run_id> <目标目录>
依赖 /root/.ws_gh_token；只下载 zip artifact 并解压到目标目录/<artifact名>/。
"""
import io, json, os, sys, urllib.request, zipfile

RUN_ID = sys.argv[1]
DEST = sys.argv[2]
TOKEN = open('/root/.ws_gh_token').read().strip()
API = 'https://api.github.com'


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

_no_redirect = urllib.request.build_opener(_NoRedirect)


def get(url, follow_blob=False):
    if follow_blob:
        with urllib.request.urlopen(url, timeout=300) as r:
            return r.read()
    req = urllib.request.Request(url, headers={
        'Authorization': 'token ' + TOKEN,
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'agentpad-artifact-fetcher',
    })
    try:
        with _no_redirect.open(req, timeout=120) as r:
            return r.read()
    except urllib.error.HTTPError as e:
        if e.code in (301, 302, 303, 307, 308):
            loc = e.headers.get('Location')
            if loc:
                return get(loc, follow_blob=True)
        raise


meta = json.loads(get(f'{API}/repos/vxggm/agent-platform/actions/runs/{RUN_ID}/artifacts?per_page=100'))
arts = meta.get('artifacts', [])
os.makedirs(DEST, exist_ok=True)
print(f'RUN {RUN_ID} -> {len(arts)} artifacts')
for a in arts:
    name = a['name']
    out = os.path.join(DEST, name)
    os.makedirs(out, exist_ok=True)
    raw = get(f'{API}/repos/vxggm/agent-platform/actions/artifacts/{a["id"]}/zip')
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        z.extractall(out)
    files = []
    for r, _, fs in os.walk(out):
        for f in fs:
            p = os.path.join(r, f)
            files.append((os.path.relpath(p, out), os.path.getsize(p)))
    print(f'  [{name}] {len(files)} files, {sum(s for _, s in files):,} B')
    for rel, size in files[:12]:
        print(f'     {rel}  ({size:,} B)')
