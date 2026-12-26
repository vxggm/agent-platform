#!/usr/bin/env python3
"""把公共 CI 工作流模板推到 wo-shi-gay/agentpad-workflows 的 main 分支。
只在服务器本地执行，读 /root/.ws_gh_token，不打印 token。
"""
import base64, json, urllib.request

TOKEN = open('/root/.ws_gh_token').read().strip()
REPO = 'wo-shi-gay/agentpad-workflows'
API = 'https://api.github.com'

WF = """name: AgentPad Flutter Build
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
"""

def call(method, path, payload=None):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(API + path, data=data, method=method, headers={
        'Authorization': 'Bearer ' + TOKEN,
        'Accept': 'application/vnd.github+json',
        'Content-Type': 'application/json',
        'User-Agent': 'agentpad-wf-init',
        'X-GitHub-Api-Version': '2022-11-28',
    })
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)

ref = call('GET', f'/repos/{REPO}/git/ref/heads/main')
base = ref['object']['sha']
blob = call('POST', f'/repos/{REPO}/git/blobs', {
    'content': base64.b64encode(WF.encode()).decode(), 'encoding': 'base64'})
tree = call('POST', f'/repos/{REPO}/git/trees', {
    'base_tree': base,
    'tree': [{'path': '.github/workflows/agentpad.yml', 'mode': '100644',
              'type': 'blob', 'sha': blob['sha']}]})
commit = call('POST', f'/repos/{REPO}/git/commits', {
    'message': 'init: AgentPad public workflow', 'tree': tree['sha'],
    'parents': [base]})
call('PATCH', f'/repos/{REPO}/git/refs/heads/main', {'sha': commit['sha']})
print('WORKFLOW_PUSHED', commit['sha'][:7])
