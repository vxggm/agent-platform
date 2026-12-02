#!/bin/bash
# ============================================================
# Cocoon AI OS 1.0 —— 4 架构批量构建 + 生成清单
# 在 CI 里跑（ubuntu-24.04 runner 是 amd64）：
#   amd64 直接构建；arm64/armhf/i386 走 qemu-user-static。
#
# 【i386 的坑（必须知道）】
#   Debian 13 trixie 已把 i386 降级为「部分架构」，
#   只保留少量库用于 wine/steam，不再提供完整发行版。
#   debootstrap i386 trixie 会失败。
#   → 32 位 x86 分包改用 Debian 12 bookworm（i386 完整支持到 2028）。
# ============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

OUT="$SCRIPT_DIR/out"
mkdir -p "$OUT"

build_one() {
  local abi="$1" suite="$2"
  echo ""
  echo "################ $abi ($suite) ################"
  SUITE="$suite" sudo -E bash "$SCRIPT_DIR/build-rootfs.sh" "$abi"
}

build_one arm64-v8a   trixie
build_one armeabi-v7a trixie
build_one x86_64      trixie
build_one x86         bookworm   # Debian 13 无完整 i386

# ---------- 生成给 App 用的清单 ----------
echo ""
echo "==> 生成 manifest.json"
python3 - "$OUT" <<'PY'
import json, os, sys, glob

out = sys.argv[1]
items = []
for jf in sorted(glob.glob(os.path.join(out, "cocoon-*.json"))):
    with open(jf, encoding="utf-8") as f:
        items.append(json.load(f))

by_abi = {it["abi"]: it for it in items}

manifest = {
    "os": "Cocoon AI OS",
    "version": "1.0",
    "base": "Debian 13.8 trixie / 12 bookworm(i386)",
    "arch_index": by_abi,
    "files": items,
}
path = os.path.join(out, "manifest.json")
with open(path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, ensure_ascii=False, indent=2)

print(open(path, encoding="utf-8").read())
PY

echo ""
echo "==> 产物清单"
ls -lh "$OUT"