#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# 校验 config/devices/*.config 是否与主树 target/linux/rtl9617c/image/Makefile 中的设备列表一致。
# 防止：设备被重命名 / 删除后，云编译仓库里的片段变成“幽灵配置”。
#
# 用法：bash scripts/check-devices.sh [--strict]
#   --strict  主树存在但本仓库缺失的设备也视为错误（默认仅告警）
#
# 环境变量：SRC_REPO / SRC_BRANCH（默认 crysister/rtl9617c-immortalwrt master）

set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

ROOT="$(repo_root)"
SRC_REPO="${SRC_REPO:-https://github.com/crysister/rtl9617c-immortalwrt.git}"
SRC_BRANCH="${SRC_BRANCH:-master}"
STRICT=0
if [ "${1:-}" = "--strict" ]; then
	STRICT=1
fi

# 从 git URL 推导 raw 地址
RAW_BASE="${SRC_REPO%.git}"
case "$RAW_BASE" in
	https://github.com/*) RAW_BASE="https://raw.githubusercontent.com/${RAW_BASE#https://github.com/}" ;;
	*) die "仅支持 GitHub HTTPS 仓库地址：$SRC_REPO" ;;
esac
URL="$RAW_BASE/$SRC_BRANCH/target/linux/rtl9617c/image/Makefile"

TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

log "拉取上游设备列表：$URL"
curl -fsSL "$URL" -o "$TMP" || die "下载失败：$URL"

UPSTREAM=()
while IFS= read -r id; do
	[ -n "$id" ] || continue
	# Device/Default 是模板定义，不是可选机型
	[ "$id" != "Default" ] || continue
	UPSTREAM+=("$id")
done < <(sed -n 's/^define Device\/\([A-Za-z0-9_]*\)$/\1/p' "$TMP" | sort -u)

[ "${#UPSTREAM[@]}" -gt 0 ] || die "未能从上游 image/Makefile 解析出任何设备，请检查主树结构是否变化"

LOCAL=()
while IFS= read -r f; do
	LOCAL+=("$(basename "$f" .config)")
done < <(find "$ROOT/config/devices" -maxdepth 1 -name '*.config' | sort)

log "  上游 ${#UPSTREAM[@]} 个设备，本仓库 ${#LOCAL[@]} 个片段"

RC=0
for id in "${LOCAL[@]}"; do
	found=0
	for u in "${UPSTREAM[@]}"; do
		[ "$u" = "$id" ] && found=1 && break
	done
	if [ "$found" -eq 0 ]; then
		warn "本仓库存在上游已不存在的设备片段：$id"
		RC=1
	fi
done

for u in "${UPSTREAM[@]}"; do
	found=0
	for id in "${LOCAL[@]}"; do
		[ "$u" = "$id" ] && found=1 && break
	done
	if [ "$found" -eq 0 ]; then
		if [ "$STRICT" -eq 1 ]; then
			warn "主树新增设备但本仓库缺少片段：$u"
			RC=1
		else
			log "  提示：主树设备 $u 尚未在本仓库建片段（新增设备待支持）"
		fi
	fi
done

if [ "$RC" -eq 0 ]; then
	log "设备列表一致"
fi
exit "$RC"
