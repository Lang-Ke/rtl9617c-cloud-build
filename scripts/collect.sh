#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# 收集固件产物：sysupgrade / recovery 镜像 + 校验和 + 来源清单 + diffconfig + manifest.json
#
# 环境变量：
#   DEVICE            设备 id
#   PROFILE           配置档位
#   WORKDIR           源码树目录（默认 ./openwrt）
#   ARTIFACT_DIR      产物根目录（默认 ./artifacts）
#   COLLECT_PACKAGES  1 = 额外打包 bin/targets/.../packages（自建 opkg 源用，体积较大）

set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

DEVICE="${DEVICE:?必须指定 DEVICE}"
PROFILE="${PROFILE:-standard}"
WORKDIR="${WORKDIR:-$PWD/openwrt}"
ARTIFACT_DIR="${ARTIFACT_DIR:-$PWD/artifacts}"
COLLECT_PACKAGES="${COLLECT_PACKAGES:-0}"

BIN_DIR="$WORKDIR/bin/targets/rtl9617c/generic"
OUT_DIR="$ARTIFACT_DIR/firmware/$DEVICE"

[ -d "$BIN_DIR" ] || die "找不到产物目录 $BIN_DIR（编译是否失败？）"

log "收集 $DEVICE 固件产物"
mkdir -p "$OUT_DIR"

shopt -s nullglob
IMAGES=("$BIN_DIR"/*"$DEVICE"*-sysupgrade.itb)
RECOVERY=("$BIN_DIR"/*"$DEVICE"*recovery*.itb)

[ "${#IMAGES[@]}" -gt 0 ] || {
	warn "$BIN_DIR 中现有镜像："
	ls -1 "$BIN_DIR" | head -40 >&2
	die "未找到 $DEVICE 的 sysupgrade.itb"
}

cp -f "${IMAGES[@]}" "$OUT_DIR/"
if [ "${#RECOVERY[@]}" -gt 0 ]; then
	cp -f "${RECOVERY[@]}" "$OUT_DIR/"
else
	warn "未找到 recovery/initramfs 镜像（CONFIG_TARGET_ROOTFS_INITRAMFS 未启用？）"
fi

if [ "$COLLECT_PACKAGES" = "1" ] && [ -d "$BIN_DIR/packages" ]; then
	log "  打包 ipk 仓库（COLLECT_PACKAGES=1）"
	mkdir -p "$OUT_DIR/packages"
	cp -f "$BIN_DIR"/packages/*.ipk "$OUT_DIR/packages/" 2>/dev/null || warn "packages 目录为空"
	[ -f "$BIN_DIR/packages/Packages" ] && cp -f "$BIN_DIR/packages/Packages" "$OUT_DIR/packages/" || true
fi

# 复现信息
for f in "diffconfig-$DEVICE.config" "source-manifest.json" "defconfig-$DEVICE.log"; do
	[ -f "$ARTIFACT_DIR/$f" ] && cp -f "$ARTIFACT_DIR/$f" "$OUT_DIR/" || true
done
[ -f "$ARTIFACT_DIR/build.log" ] && cp -f "$ARTIFACT_DIR/build.log" "$OUT_DIR/build.log" || true

log "  生成 sha256 校验和"
(cd "$OUT_DIR" && find . -maxdepth 1 -type f ! -name 'sha256sums.txt' ! -name 'manifest.json' \
	-exec sha256sum {} + | sed 's#\./##' | sort -k2 > sha256sums.txt)

log "  生成 manifest.json"
python3 - "$OUT_DIR" "$DEVICE" "$PROFILE" <<'PY'
import datetime, hashlib, json, os, sys

out_dir, device, profile = sys.argv[1], sys.argv[2], sys.argv[3]
files = []
for name in sorted(os.listdir(out_dir)):
    path = os.path.join(out_dir, name)
    if not os.path.isfile(path) or name in ("manifest.json",):
        continue
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    files.append({"name": name, "size": os.path.getsize(path), "sha256": h.hexdigest()})

source_manifest = None
sm = os.path.join(out_dir, "source-manifest.json")
if os.path.exists(sm):
    with open(sm, encoding="utf-8") as fh:
        source_manifest = json.load(fh)

data = {
    "device": device,
    "profile": profile,
    "collected_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "source": source_manifest,
    "files": files,
}
with open(os.path.join(out_dir, "manifest.json"), "w", encoding="utf-8") as fh:
    json.dump(data, fh, indent=2, ensure_ascii=False)
    fh.write("\n")

total = sum(f["size"] for f in files)
print(f"  {len(files)} 个文件，合计 {total / 1024 / 1024:.2f} MiB")
PY

log "产物目录：$OUT_DIR"
ls -lh "$OUT_DIR" | tail -n +2
