#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# 云编译编排入口：宿主依赖 → 源码 → 配置 → 校验 → 编译 → 收集产物。
# 本地与 GitHub Actions 共用同一套流程，保证“云上编出来的”和“本地编出来的”一致。
#
# 用法：
#   DEVICE=youhua_pt1500_h10_2p5g PROFILE=standard bash scripts/build.sh
#
# 环境变量（均可选，除 DEVICE）：
#   DEVICE              设备 id（config/devices/<device>.config）
#   PROFILE             standard | full（默认 standard）
#                       standard = 日常出包（LuCI 简体中文 + PON/PE/QoS 面板）
#                       full     = 追加 FTTR 与 FXS 语音（需 rust/host，耗时显著增加）
#   EXTRA_CONFIG        附加配置片段路径
#   SRC_REPO/SRC_BRANCH/SRC_COMMIT   主树来源（默认 master）
#   FEED_REPO/FEED_REF                rtl9617c feed 来源（默认沿用主树配置）
#   APPLY_LUCI_PATCHES  1 = 应用 feed 自带 LuCI 补丁
#   COLLECT_PACKAGES    1 = 额外收集 ipk 仓库
#   INSTALL_HOST_DEPS   1 = 先安装宿主依赖（CI 中由 workflow 单独执行）
#   JOBS                并行任务数（默认 nproc）
#   MAKE_FLAGS          追加给 make 的参数（如 V=s）
#   WORKDIR             源码树目录（默认 ./openwrt）
#   ARTIFACT_DIR        产物目录（默认 ./artifacts）

set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

: "${DEVICE:?必须指定 DEVICE，例如 DEVICE=youhua_pt1500_h10_2p5g}"
PROFILE="${PROFILE:-standard}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 2)}"
INSTALL_HOST_DEPS="${INSTALL_HOST_DEPS:-0}"
MAKE_FLAGS="${MAKE_FLAGS:-}"

export WORKDIR="${WORKDIR:-$PWD/openwrt}"
export ARTIFACT_DIR="${ARTIFACT_DIR:-$PWD/artifacts}"
export DEVICE PROFILE

mkdir -p "$ARTIFACT_DIR"

log "==== rtl9617c 云编译 ===="
log "设备=$DEVICE 档位=$PROFILE 并行=$JOBS"
log "源码树=$WORKDIR 产物=$ARTIFACT_DIR"

if [ "$INSTALL_HOST_DEPS" = "1" ]; then
	bash "$HERE/host-deps.sh"
fi

bash "$HERE/prepare-source.sh"
bash "$HERE/make-config.sh"
bash "$HERE/verify-config.sh"

cd "$WORKDIR"
BUILD_LOG="$ARTIFACT_DIR/build.log"
: > "$BUILD_LOG"

log "准备 Rust 工具链（full 档位需要；失败时自动回落源码构建）"
bash "$HERE/prepare-rust.sh" || warn "prepare-rust.sh 异常退出，回落源码构建 rust/host"

log "下载源码包（make download）"
if ! make download -j"$JOBS" 2>&1 | tee -a "$BUILD_LOG"; then
	warn "make download 失败，尝试继续完整编译（部分包会在编译期重新下载）"
fi

log "开始编译（预计 40–180 分钟，取决于 runner 与档位）"
START_TS=$(date +%s)
set +e
# shellcheck disable=SC2086
make -j"$JOBS" $MAKE_FLAGS 2>&1 | tee -a "$BUILD_LOG"
MAKE_RC=${PIPESTATUS[0]}
set -e

# 并行编译失败时自动改用串行 + 详细日志重试。偶发失败（并行竞态、内存不足、
# 日志被冲掉导致无法定位）大多能靠这一步拿到可诊断的报错；代价是重跑更慢。
if [ "$MAKE_RC" -ne 0 ]; then
	warn "并行编译失败（退出码 $MAKE_RC），改用 make -j1 V=s 串行重试以获取可诊断日志"
	SERIAL_LOG="$ARTIFACT_DIR/build-serial.log"
	set +e
	# shellcheck disable=SC2086
	make -j1 V=s $MAKE_FLAGS 2>&1 | tee -a "$SERIAL_LOG" | tee -a "$BUILD_LOG"
	MAKE_RC=${PIPESTATUS[0]}
	set -e
	if [ "$MAKE_RC" -eq 0 ]; then
		log "串行重试编译成功（日志见 $SERIAL_LOG）"
	else
		warn "串行重试同样失败（退出码 $MAKE_RC）"
	fi
fi

END_TS=$(date +%s)

if [ "$MAKE_RC" -ne 0 ]; then
	warn "编译失败（退出码 $MAKE_RC），最后 80 行日志："
	tail -n 80 "$BUILD_LOG" >&2
	warn "常见原因速查见 docs/04-排错手册.md"
	exit "$MAKE_RC"
fi

log "编译成功，用时 $(( (END_TS - START_TS) / 60 )) 分钟"

bash "$HERE/collect.sh"

log "==== 完成 ===="
