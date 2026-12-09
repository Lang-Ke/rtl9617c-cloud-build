#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# 将 rtl9617c-packages 的全部子模块更新到各自跟踪分支的最新提交，并把新指针加入暂存区。
# 不做 commit / push —— 由工作流或维护者决定如何提交。
#
# 用法：bash scripts/bump-submodules.sh [--dry-run]
#   --dry-run  只打印将要发生的变更，不改动工作区
#
# 放置位置：crysister/rtl9617c-packages 仓库的 scripts/ 目录

set -euo pipefail

DRY_RUN=0
if [ "${1:-}" = "--dry-run" ]; then
	DRY_RUN=1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

[ -f .gitmodules ] || { echo "当前目录不是 rtl9617c-packages 仓库根目录" >&2; exit 1; }

git submodule update --init --recursive

# 从 .gitmodules 解析 path / branch，避免依赖 submodule foreach 的变量语义
mapfile -t ENTRIES < <(git config -f .gitmodules --get-regexp '^submodule\..*\.path$' | awk '{print $1" "$2}')

[ "${#ENTRIES[@]}" -gt 0 ] || { echo "未解析到任何子模块" >&2; exit 1; }

for entry in "${ENTRIES[@]}"; do
	key="${entry%% *}"
	path="${entry#* }"
	name="${key#submodule.}"
	name="${name%.path}"
	branch="$(git config -f .gitmodules --get "submodule.${name}.branch" || true)"
	[ -n "$branch" ] || branch="main"

	before="$(git -C "$path" rev-parse HEAD 2>/dev/null || echo '<未初始化>')"
	echo "==> ${name} (${path}) 跟踪分支 ${branch}  当前 ${before}"

	if [ "$DRY_RUN" -eq 1 ]; then
		git -C "$path" fetch --depth=1 origin "$branch" || echo "    [dry-run] fetch 失败，跳过"
		remote="$(git -C "$path" rev-parse FETCH_HEAD 2>/dev/null || echo '<未知>')"
		echo "    远端最新 ${remote}"
		continue
	fi

	git -C "$path" fetch --depth=1 origin "$branch"
	git -C "$path" checkout -q FETCH_HEAD
	git -C "$path" submodule update --init --recursive || true

	after="$(git -C "$path" rev-parse HEAD)"
	if [ "$before" = "$after" ]; then
		echo "    已是最新"
	else
		echo "    ${before} -> ${after}"
	fi
done

if [ "$DRY_RUN" -eq 1 ]; then
	echo "dry-run 结束，未改动工作区"
	exit 0
fi

git add -A
echo
echo "已暂存的子模块指针变更："
git diff --cached --submodule=log --stat || true

if git diff --cached --quiet; then
	echo "全部子模块均已是最新，无需提交"
fi
