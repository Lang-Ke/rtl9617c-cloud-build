#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# 云编译项目公共日志与工具函数。所有脚本通过 source 引入。

set -euo pipefail

if [ -t 1 ]; then
	C_RESET=$'\033[0m'; C_BLUE=$'\033[1;34m'; C_YELLOW=$'\033[1;33m'; C_RED=$'\033[1;31m'
else
	C_RESET=""; C_BLUE=""; C_YELLOW=""; C_RED=""
fi

log()  { printf '%s[%s]%s %s\n' "$C_BLUE"  "$(date +%H:%M:%S)" "$C_RESET" "$*"; }
warn() { printf '%s[WARN]%s %s\n'  "$C_YELLOW" "$C_RESET" "$*" >&2; }
die()  { printf '%s[FATAL]%s %s\n' "$C_RED"    "$C_RESET" "$*" >&2; exit 1; }

need_cmd() {
	command -v "$1" >/dev/null 2>&1 || die "缺少必需命令: $1"
}

# 依次尝试多个候选命令名，返回第一个可用的
pick_cmd() {
	local c
	for c in "$@"; do
		if command -v "$c" >/dev/null 2>&1; then
			printf '%s' "$c"
			return 0
		fi
	done
	return 1
}

# 仓库内路径（scripts/ 的上一级）
repo_root() {
	cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd
}

# 解析档位继承链：config/profiles/<name>.inherit 中每行一个基础档位。
# 输出顺序为“基础在前、派生在后”，即后者的同名符号覆盖前者。
resolve_profile_chain() {
	local profile="$1"
	local root inherit base
	root="$(repo_root)"
	inherit="$root/config/profiles/$profile.inherit"

	if [ -f "$inherit" ]; then
		while IFS= read -r base || [ -n "$base" ]; do
			base="${base%%#*}"
			base="$(printf '%s' "$base" | tr -d '[:space:]')"
			[ -n "$base" ] || continue
			[ -f "$root/config/profiles/$base.config" ] \
				|| die "档位 $profile 继承了不存在的档位：$base"
			resolve_profile_chain "$base"
		done < "$inherit"
	fi

	printf '%s\n' "$profile"
}
