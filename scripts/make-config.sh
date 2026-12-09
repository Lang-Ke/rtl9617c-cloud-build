#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# 组装 .config 并归档 diffconfig。
#
# 片段顺序（即优先级，后覆盖前）：
#   1. config/target.config                目标基线
#   2. config/devices/<device>.config      设备选择 + 机型专属包
#   3. config/profiles/<profile>.config    档位（含 .inherit 继承链，基础在前）
#   4. $EXTRA_CONFIG                       临时覆盖（可选）
#
# 环境变量：
#   DEVICE        设备 id（config/devices/<DEVICE>.config）
#   PROFILE       配置档位：standard | full（默认 standard）
#                 standard = 日常出包；full = 追加 FTTR 与 FXS 语音（继承 standard）
#   EXTRA_CONFIG  可选：附加配置片段路径
#   WORKDIR       源码树目录（默认 ./openwrt）
#   ARTIFACT_DIR  产物目录（默认 ./artifacts）

set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

ROOT="$(repo_root)"
DEVICE="${DEVICE:?必须指定 DEVICE（config/devices/<device>.config）}"
PROFILE="${PROFILE:-standard}"
EXTRA_CONFIG="${EXTRA_CONFIG:-}"
WORKDIR="${WORKDIR:-$PWD/openwrt}"
ARTIFACT_DIR="${ARTIFACT_DIR:-$PWD/artifacts}"

TARGET_CFG="$ROOT/config/target.config"
DEVICE_CFG="$ROOT/config/devices/$DEVICE.config"

[ -f "$TARGET_CFG" ] || die "缺少 $TARGET_CFG"
[ -f "$DEVICE_CFG" ] || die "缺少设备配置 $DEVICE_CFG（可选：$(ls "$ROOT/config/devices" | tr '\n' ' ')）"
[ -d "$WORKDIR" ]    || die "源码树不存在：$WORKDIR（先运行 scripts/prepare-source.sh）"

if [ -n "$EXTRA_CONFIG" ] && [ ! -f "$EXTRA_CONFIG" ]; then
	die "EXTRA_CONFIG 指定的文件不存在：$EXTRA_CONFIG"
fi

mapfile -t PROFILE_CHAIN < <(resolve_profile_chain "$PROFILE")
log "档位链：${PROFILE_CHAIN[*]}"

mkdir -p "$ARTIFACT_DIR"
cd "$WORKDIR"

log "组装 .config：target + device($DEVICE) + profile(${PROFILE_CHAIN[*]})"
{
	printf '# 由 rtl9617c-cloud-build 自动生成，请勿手改\n'
	printf '# device=%s profile=%s\n\n' "$DEVICE" "$PROFILE"
	printf '# ---- target ----\n'
	cat "$TARGET_CFG"
	printf '\n# ---- device: %s ----\n' "$DEVICE"
	cat "$DEVICE_CFG"
	for p in "${PROFILE_CHAIN[@]}"; do
		printf '\n# ---- profile: %s ----\n' "$p"
		cat "$ROOT/config/profiles/$p.config"
	done
	if [ -n "$EXTRA_CONFIG" ]; then
		printf '\n# ---- extra: %s ----\n' "$EXTRA_CONFIG"
		cat "$EXTRA_CONFIG"
	fi
} > .config

log "执行 make defconfig"
make defconfig 2>&1 | tee "$ARTIFACT_DIR/defconfig-$DEVICE.log"

# defconfig 会静默丢弃不存在的包名，这是配置写错最常见的信号
if grep -qiE "is not available|unknown symbol|undefined symbol" "$ARTIFACT_DIR/defconfig-$DEVICE.log"; then
	warn "defconfig 输出中出现了不可用的符号，请检查上方日志"
	grep -iE "is not available|unknown symbol|undefined symbol" "$ARTIFACT_DIR/defconfig-$DEVICE.log" | sort -u | head -20 >&2
	die "配置片段中存在无效符号"
fi

log "归档 diffconfig（可复现的最终配置）"
./scripts/diffconfig.sh > "$ARTIFACT_DIR/diffconfig-$DEVICE.config"
wc -l < "$ARTIFACT_DIR/diffconfig-$DEVICE.config" | xargs printf '  diffconfig 行数: %s\n'

log "配置生成完成"
