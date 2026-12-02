#!/usr/bin/env bash
# 安全生成平台工程脚手架的包装脚本。
#
# 【为什么必须有这个脚本】
#   `flutter create --overwrite .` 会把 **lib/main.dart 覆盖成官方计数器 Demo**
#   （还会重写 test/widget_test.dart、pubspec.yaml 的部分字段）。
#   这是 Flutter 的既定行为，不是 bug。
#
#   我们已经在线上踩过：
#     部署到 web.agentpad.ddns.ge 的页面显示
#     "Flutter Demo Home Page / You have pushed the button this many times"
#     —— 因为 CI 里 create 把我们的 lib/ 冲掉了，构建产物是 Demo。
#
# 【做法】
#   1. 先把 lib/ 和 pubspec.yaml 备份到 /tmp
#   2. 跑 flutter create（可覆盖任何东西）
#   3. 把 lib/ 和 pubspec.yaml 还原回来
#   4. 校验 main.dart 首行是我们的注释（不是 import 'package:flutter/material.dart';）
#
# 用法：
#   tools/scaffold.sh android
#   tools/scaffold.sh linux|windows|macos|ios
#   tools/scaffold.sh android,linux    # 多个平台
#
# 【不列 web】主人 2026-12-02 铁律：Web 端不再支持
#   「web 无法调用 agent 的命令，不是我们 apk 的初衷，不再支持」
#   要恢复 Web 构建，先恢复 lib/agent 的 Web 隔离方案再说。
set -euo pipefail
PLATFORMS="${1:?usage: scaffold.sh <platform[,platform...]>}"
ORG="com.agentpad"
PROJECT="workspace2"
BACKUP="/tmp/_ws2_src_backup"

echo "=== [scaffold] 平台: $PLATFORMS ==="

# ---------- 1. 备份 ----------
rm -rf "$BACKUP"
mkdir -p "$BACKUP"
cp -a lib "$BACKUP/lib"
cp -a pubspec.yaml "$BACKUP/pubspec.yaml"
MAIN_LINES=$(find "$BACKUP/lib" -name '*.dart' | wc -l)
echo "[scaffold] 已备份 lib/（$MAIN_LINES 个 dart 文件）+ pubspec.yaml"

# ---------- 2. flutter create ----------
flutter create --platforms="$PLATFORMS" \
  --org "$ORG" --project-name "$PROJECT" \
  --overwrite .

# ---------- 3. 还原 ----------
rm -rf lib
cp -a "$BACKUP/lib" lib
cp -a "$BACKUP/pubspec.yaml" pubspec.yaml
echo "[scaffold] 已还原 lib/ 与 pubspec.yaml"

# ---------- 4. 校验 ----------
if [ ! -f lib/main.dart ]; then
  echo "[scaffold] ERROR: lib/main.dart 不存在！"
  exit 1
fi

FIRST=$(head -c 80 lib/main.dart)
case "$FIRST" in
  "// 应用入口"*|"// 应用入口"*)
    echo "[scaffold] OK: lib/main.dart 是我们的（$FIRST...）"
    ;;
  *)
    echo "[scaffold] ERROR: lib/main.dart 不是我们的源码！"
    echo "  首 80 字节: $FIRST"
    exit 1
    ;;
esac

COUNT=$(find lib -name '*.dart' | wc -l)
echo "[scaffold] lib/ 文件数: $COUNT"
if [ "$COUNT" -lt 30 ]; then
  echo "[scaffold] ERROR: lib/ 文件数异常（应 >= 30）"
  exit 1
fi

echo "=== [scaffold] 完成 ==="