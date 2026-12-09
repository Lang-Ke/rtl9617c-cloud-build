#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# 准备 ImmortalWrt 源码树：克隆主树 → 可选覆盖 rtl9617c feed → 更新并安装 feeds → 校验子模块 → 记录来源清单。
#
# 环境变量：
#   SRC_REPO            主树仓库（默认 crysister/rtl9617c-immortalwrt）
#   SRC_BRANCH          主树分支（默认 master）
#   SRC_COMMIT          可选：主树固定 commit（40 位 sha）
#   FEED_REPO           rtl9617c feed 仓库（默认 crysister/rtl9617c-packages）
#   FEED_REF            可选：feed 分支名或 40 位 sha；留空则沿用主树 feeds.conf.default
#   APPLY_LUCI_PATCHES  1 = 应用 feed 自带的 LuCI 系统总览补丁
#   WORKDIR             源码树目录（默认 ./openwrt）
#   ARTIFACT_DIR        产物目录（默认 ./artifacts）

set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

SRC_REPO="${SRC_REPO:-https://github.com/crysister/rtl9617c-immortalwrt.git}"
SRC_BRANCH="${SRC_BRANCH:-master}"
SRC_COMMIT="${SRC_COMMIT:-}"
FEED_REPO="${FEED_REPO:-https://github.com/crysister/rtl9617c-packages.git}"
FEED_REF="${FEED_REF:-}"
APPLY_LUCI_PATCHES="${APPLY_LUCI_PATCHES:-0}"
WORKDIR="${WORKDIR:-$PWD/openwrt}"
ARTIFACT_DIR="${ARTIFACT_DIR:-$PWD/artifacts}"

need_cmd git
mkdir -p "$ARTIFACT_DIR"

if [ -e "$WORKDIR" ] && [ ! -d "$WORKDIR/.git" ]; then
	die "$WORKDIR 已存在且不是 git 仓库，请先清理"
fi

if [ ! -d "$WORKDIR/.git" ]; then
	log "克隆主树 $SRC_REPO ($SRC_BRANCH)"
	git clone --depth=1 --single-branch --branch "$SRC_BRANCH" --filter=blob:none "$SRC_REPO" "$WORKDIR"
else
	log "复用已有源码树 $WORKDIR"
fi

cd "$WORKDIR"

# GitHub Actions runner 在境外，源码包从国内镜像（.cn / tencent / aliyun）拉取
# 经常超时。用 jq 结构化删除这些条目，而不是 sed 删行 —— 后者会留下 JSON 尾逗号
# 导致整个文件解析失败。文件不存在时跳过（不同源码树结构差异）。
MIRRORS_FILE="./scripts/projectsmirrors.json"
if [ -f "$MIRRORS_FILE" ]; then
	if command -v jq >/dev/null 2>&1; then
		BEFORE="$(jq '[.[][] | select(test(".cn/|tencent|aliyun"))] | length' "$MIRRORS_FILE" 2>/dev/null || echo 0)"
		log "移除国内下载镜像（.cn / tencent / aliyun），当前 $BEFORE 条"
		if jq -e 'del(.[][] | select(test(".cn/|tencent|aliyun")))' \
			"$MIRRORS_FILE" > "$MIRRORS_FILE.tmp" 2>/dev/null; then
			mv -- "$MIRRORS_FILE.tmp" "$MIRRORS_FILE"
			AFTER="$(jq '[.[][] | select(test(".cn/|tencent|aliyun"))] | length' "$MIRRORS_FILE" 2>/dev/null || echo 0)"
			log "  剩余国内镜像条目：$AFTER"
		else
			rm -f "$MIRRORS_FILE.tmp"
			warn "projectsmirrors.json 解析失败，保留原样（不影响构建）"
		fi
	else
		warn "缺少 jq，跳过国内镜像清理（不影响构建）"
	fi
fi

if [ -n "$SRC_COMMIT" ]; then
	if ! [[ "$SRC_COMMIT" =~ ^[0-9a-f]{40}$ ]]; then
		die "SRC_COMMIT 必须是 40 位 sha：$SRC_COMMIT"
	fi
	log "检出指定主树 commit $SRC_COMMIT"
	git fetch --depth=1 origin "$SRC_COMMIT"
	git checkout -q FETCH_HEAD
fi

# feed 覆盖：scripts/feeds 中 feeds.conf 存在时不会再读取 feeds.conf.default，
# 因此必须基于 default 整体生成，只替换 rtl9617c 那一行。
if [ -n "$FEED_REF" ]; then
	if [[ "$FEED_REF" =~ ^[0-9a-f]{40}$ ]]; then
		FEED_SUFFIX="^$FEED_REF"
	else
		FEED_SUFFIX=";$FEED_REF"
	fi
	log "覆盖 rtl9617c feed → ${FEED_REPO}${FEED_SUFFIX}"
	sed -E "s#^src-git[[:space:]]+rtl9617c[[:space:]]+.*#src-git rtl9617c ${FEED_REPO}${FEED_SUFFIX}#" \
		feeds.conf.default > feeds.conf
	grep -q '^src-git[[:space:]]\+rtl9617c[[:space:]]' feeds.conf \
		|| printf 'src-git rtl9617c %s%s\n' "$FEED_REPO" "$FEED_SUFFIX" >> feeds.conf
fi

log "更新 feeds（含 rtl9617c 及其 10 个子模块）"
./scripts/feeds update -a

log "安装 feeds"
./scripts/feeds install -a

FEED_DIR="$WORKDIR/feeds/rtl9617c"
[ -d "$FEED_DIR" ] || die "feeds/rtl9617c 不存在：主树 feeds.conf.default 是否被改动？"

# 子模块完整性校验：src-git 的 post_update 会自动 submodule update，
# 但一旦网络抖动或 .gitmodules 变更就会出现“空目录”，编译期才报错，排查成本高。
log "校验 rtl9617c feed 子模块完整性"
SUBMODULE_PATHS=()
while IFS= read -r line; do
	line="${line#"${line%%[![:space:]]*}"}"
	case "$line" in
		path[[:space:]]*=*) SUBMODULE_PATHS+=("${line#*=}") ;;
	esac
done < "$FEED_DIR/.gitmodules"

[ "${#SUBMODULE_PATHS[@]}" -gt 0 ] || die "无法从 $FEED_DIR/.gitmodules 解析子模块路径"

MISSING=()
for raw in "${SUBMODULE_PATHS[@]}"; do
	p="$(printf '%s' "$raw" | tr -d '[:space:]')"
	[ -n "$p" ] || continue
	if [ -z "$(ls -A "$FEED_DIR/$p" 2>/dev/null)" ]; then
		MISSING+=("$p")
	fi
done

if [ "${#MISSING[@]}" -gt 0 ]; then
	for p in "${MISSING[@]}"; do
		warn "子模块未初始化（空目录）：$p"
	done
	die "rtl9617c feed 子模块不完整，请检查网络或 .gitmodules"
fi
log "  ${#SUBMODULE_PATHS[@]} 个子模块均已就绪"

if [ "$APPLY_LUCI_PATCHES" = "1" ]; then
	log "应用 feed 自带 LuCI 补丁"
	sh "$FEED_DIR/apply-luci-patches.sh" "$WORKDIR"
fi

log "生成源码来源清单"
python3 - "$WORKDIR" "$ARTIFACT_DIR/source-manifest.json" <<'PY'
import datetime, json, os, subprocess, sys

workdir, out = sys.argv[1], sys.argv[2]

def sha(path):
    try:
        return subprocess.check_output(["git", "-C", path, "rev-parse", "HEAD"],
                                       text=True, stderr=subprocess.DEVNULL).strip()
    except Exception:
        return None

feed = os.path.join(workdir, "feeds", "rtl9617c")
submodules = {}
gitmodules = os.path.join(feed, ".gitmodules")
if os.path.exists(gitmodules):
    for line in open(gitmodules, encoding="utf-8"):
        s = line.strip()
        if s.startswith("path"):
            rel = s.split("=", 1)[1].strip()
            submodules[rel] = sha(os.path.join(feed, rel))

data = {
    "generated_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "main_tree": sha(workdir),
    "feed": sha(feed),
    "submodules": submodules,
}
with open(out, "w", encoding="utf-8") as fh:
    json.dump(data, fh, indent=2, ensure_ascii=False)
    fh.write("\n")
print(f"  -> {out}")
PY

log "源码准备完成：$WORKDIR"
