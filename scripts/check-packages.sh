#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# 校验配置片段里引用的 rtl9617c-packages 包名是否真实存在。
# 防止：包被重命名 / 从子模块移除后，云编译配置静默失效（defconfig 会直接丢弃符号）。
#
# 用法：bash scripts/check-packages.sh
# 环境变量：FEED_REPO（默认 crysister/rtl9617c-packages）

set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

ROOT="$(repo_root)"
FEED_REPO="${FEED_REPO:-https://github.com/crysister/rtl9617c-packages.git}"

# 本仓库配置中可能出现、且必须由 rtl9617c feed 提供的包名前缀
FEED_OWNED_RE='^(rtl9617c-|kmod-rtl9617c-|luci-app-rtl9617c-|luci-i18n-rtl9617c-|kmod-tyfza1-|luci-app-fttr$|openwrt-fttr$|fttr-omci-agent$)'

log "从配置片段提取 feed 包名"
mapfile -t NAMES < <(
	grep -rhoE 'CONFIG_PACKAGE_[A-Za-z0-9._-]+' "$ROOT/config" \
		| sed 's/^CONFIG_PACKAGE_//' \
		| sort -u \
		| grep -E "$FEED_OWNED_RE" || true
)

if [ "${#NAMES[@]}" -eq 0 ]; then
	log "配置片段未引用任何 feed 包，跳过"
	exit 0
fi
log "  待校验包名 ${#NAMES[@]} 个"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

log "克隆 feed（含子模块）：$FEED_REPO"
git clone -q --depth=1 --recurse-submodules --shallow-submodules "$FEED_REPO" "$TMP/feed" \
	|| die "feed 克隆失败"

MISSING=()
for name in "${NAMES[@]}"; do
	found=0
	# 1) luci.mk 风格包：目录名即包名（可能嵌套在子模块内）
	if [ -n "$(find "$TMP/feed" -maxdepth 3 -type d -name "$name" -not -path '*/.git/*' -print -quit)" ]; then
		found=1
	fi
	# 2) 显式声明的包 / 内核包
	if [ "$found" -eq 0 ] && grep -rqE "^define (Package|KernelPackage)/${name}\$" \
		--include=Makefile --exclude-dir=.git "$TMP/feed"; then
		found=1
	fi
	if [ "$found" -eq 0 ]; then
		MISSING+=("$name")
	fi
done

if [ "${#MISSING[@]}" -gt 0 ]; then
	for n in "${MISSING[@]}"; do
		warn "feed 中找不到包：$n"
	done
	die "共 ${#MISSING[@]} 个包名无效，请核对 config/ 与 feed 子模块"
fi

log "全部 ${#NAMES[@]} 个 feed 包名有效"
