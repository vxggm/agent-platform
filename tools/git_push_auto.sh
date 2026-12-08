#!/bin/bash
# 智能推送：先直连测 GitHub，通就直连；不通（国内 IP + APN 关）才挂香港代理。
# 用法：bash tools/git_push_auto.sh [仓库路径] [提交信息]
#   例：bash tools/git_push_auto.sh /root/_fl_ci "本次改动"
# 不传参则默认同步+提交当前所有改动并推送。
set -uo pipefail

REPO="${1:-/root/_fl_ci}"
MSG="${2:-auto: $(date +%Y-%m-%d\ %H:%M)}"
PROXY='http://agentpad:t8Kq2mZp9L@38.147.186.70:8888'

cd "$REPO" || exit 1

# 1) 探测出口 IP（ informational）
IP=$(timeout 8 curl -s --noproxy '*' https://api.ipify.org 2>/dev/null)
echo "[push] 出口 IP: ${IP:-未知}"

# 2) 直连探测（最可靠判据，不靠 IP 归属地猜）
if timeout 12 git ls-remote https://github.com/vxggm/agent-platform HEAD 2>/dev/null | grep -q '[0-9a-f]\{40\}'; then
  echo "[push] 直连 GitHub 可用 → 直连推送"
  timeout 180 git push origin main && exit 0
  echo "[push] 直连推送失败，回退代理…"
fi

# 3) 直连不通 → 挂代理
echo "[push] 直连不通（国内 IP/APN 关）→ 挂香港代理"
timeout 180 git -c http.proxy="$PROXY" push origin main