#!/bin/bash
# 二代官方模型后端部署脚本（在服务器 38.147.186.70 上执行）。
# 用法：把 official-api-linux-amd64 + models.json + 本目录 scp 到 /opt/official-backend/，
#       然后 bash deploy.sh
set -e

echo '== 1. 安装二进制与数据 =='
mkdir -p /opt/official-backend
# 假设当前目录已含 official-api-linux-amd64 / models.json / official-api.service
install -m 755 official-api-linux-amd64 /opt/official-backend/official-api
install -m 644 models.json /opt/official-backend/models.json
install -m 644 official-api.service /etc/systemd/system/official-api.service

echo '== 2. 启动服务 =='
systemctl daemon-reload
systemctl stop official-api 2>/dev/null || true
systemctl enable official-api
systemctl start official-api
sleep 2
systemctl status official-api --no-pager | head -12

echo '== 3. 本地自检 =='
curl -s http://127.0.0.1:8105/api/models | python3 -c 'import sys,json;d=json.load(sys.stdin);print("models:",d.get("data",{}).get("total"))'
curl -s http://127.0.0.1:8105/api/config | python3 -c 'import sys,json;d=json.load(sys.stdin);print("recharge:",d["data"]["rechargeUrl"])'

echo '== 4. Apache 反代（并入 agent-app-443.conf 的 VirtualHost）=='
echo '把 apache-official.conf 里的两行 ProxyPass/ProxyPassReverse 加进 app.agentpad.ddns.ge 的 443 vhost：'
echo '  ProxyPass /official http://127.0.0.1:8105'
echo '  ProxyPassReverse /official http://127.0.0.1:8105'
echo '然后: apache2ctl configtest && systemctl reload apache2'
echo '验证: curl -s https://app.agentpad.ddns.ge/official/api/config | head -c 200'
echo '== DONE =='