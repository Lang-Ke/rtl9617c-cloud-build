#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# 用 runner 自带的 rustup 工具链替代从源码构建 rust/host。
#
# 背景：openwrt-fttr 声明 PKG_BUILD_DEPENDS:=rust/host，会从源码 bootstrap
# 整个 Rust 宿主工具链，4 核 runner 上额外 40–90 分钟（full 档位的主要成本）。
# 这里改为把 runner 上已装好的 rustup 工具链软链进 staging_dir/host，
# 让 OpenWrt 走正常 host stamp 流程但跳过下载与编译。
#
# 环境变量：
#   WORKDIR        源码树目录（默认 ./openwrt）
#   ARTIFACT_DIR   产物目录（默认 ./artifacts），rust 报告写入其中
#
# 失败策略（重要）：任何一步不满足都「告警 + 回落源码构建」，绝不中断固件构建。
# 只有 runner 上根本没有 rustup 才算硬错误。

set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

WORKDIR="${WORKDIR:-$PWD/openwrt}"
ARTIFACT_DIR="${ARTIFACT_DIR:-$PWD/artifacts}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

RUST_FEED="$WORKDIR/feeds/packages/lang/rust"
RUST_MAKEFILE="$RUST_FEED/Makefile"
REPORT="$ARTIFACT_DIR/rust-toolchain.txt"

mkdir -p "$ARTIFACT_DIR"

report() {
	printf '%s\n' "$*" | tee -a "$REPORT"
}

# ---- 1. feed 里没有 rust 包（例如精简分支）→ 直接跳过 ----------------------
if [ ! -f "$RUST_MAKEFILE" ] || [ ! -f "$RUST_FEED/rust-values.mk" ]; then
	report "rust feed 不可用，跳过预编译 Rust 工具链（不影响固件构建）"
	exit 0
fi

# ---- 2. 向 feed 查询 target triple，保证 CI 与 OpenWrt 用同一套映射 -------
cd "$WORKDIR"
if ! RUST_TARGET="$(make --no-print-directory -s -f - TOPDIR="$PWD" ci-rust-target 2>/dev/null <<'MAKE'
include $(TOPDIR)/rules.mk
include $(TOPDIR)/feeds/packages/lang/rust/rust-values.mk
.PHONY: ci-rust-target
ci-rust-target:
	@printf '%s\n' '$(RUSTC_TARGET_ARCH)'
MAKE
)"; then
	report "rust feed 未暴露 RUSTC_TARGET_ARCH，跳过预编译 Rust 工具链"
	exit 0
fi

if [ -z "${RUST_TARGET//[[:space:]]/}" ]; then
	report "RUSTC_TARGET_ARCH 为空，跳过预编译 Rust 工具链"
	exit 0
fi

# ---- 3. 定位 rustup --------------------------------------------------------
RUSTUP_BIN="$(command -v rustup || true)"
if [ -z "$RUSTUP_BIN" ]; then
	for candidate in "$HOME/.cargo/bin/rustup" /usr/bin/rustup; do
		if [ -x "$candidate" ]; then
			RUSTUP_BIN="$candidate"
			break
		fi
	done
fi
if [ -z "$RUSTUP_BIN" ]; then
	die "runner 上找不到 rustup，无法提供预编译 Rust 工具链"
fi
PATH="$(dirname "$RUSTUP_BIN"):$PATH"
export PATH

RUST_TOOLCHAIN="$(rustup show active-toolchain | awk '{print $1}')"
report "Rust 工具链：$RUST_TOOLCHAIN"
report "Rust 目标：$RUST_TARGET"

# ---- 4. 安装 target 并自检 -------------------------------------------------
rustup target add --toolchain "$RUST_TOOLCHAIN" "$RUST_TARGET"
RUST_ROOT="$(rustup run "$RUST_TOOLCHAIN" rustc --print sysroot)"

if [ ! -d "$RUST_ROOT/lib/rustlib/$RUST_TARGET/lib" ]; then
	report "警告：$RUST_ROOT/lib/rustlib/$RUST_TARGET/lib 不存在，回落源码构建"
	exit 0
fi
for tool in cargo rustc rustdoc; do
	if [ ! -x "$RUST_ROOT/bin/$tool" ]; then
		report "警告：$RUST_ROOT/bin/$tool 不可执行，回落源码构建"
		exit 0
	fi
done

# ---- 5. 注入 ci-prebuilt.mk（在 OpenWrt 展开 host build 规则之前）--------
{
	printf 'CI_RUST_ROOT:=%s\n' "$RUST_ROOT"
	cat "$SCRIPT_DIR/rust-prebuilt.mk"
} > "$RUST_FEED/ci-prebuilt.mk"

# HostBuild 锚点不存在时（feed 结构不同）只告警，回落源码编译，不中断构建。
# 注意：这里必须用固定字符串匹配（-F）。BRE 里 `\$` 并不能可靠匹配字面 `$`，
# 曾因此误判「缺少锚点」，导致 full 档位白跑一次源码 bootstrap。
HOSTBUILD_ANCHOR='$(eval $(call HostBuild))'
if grep -Fqx "$HOSTBUILD_ANCHOR" "$RUST_MAKEFILE"; then
	# 先删旧注入（重跑幂等），再在锚点行前插入 include
	sed -i '/^include \.\/ci-prebuilt\.mk$/d' "$RUST_MAKEFILE"
	sed -i "/^$(printf '%s' "$HOSTBUILD_ANCHOR" | sed 's/[\/&]/\\&/g')$/i include ./ci-prebuilt.mk" "$RUST_MAKEFILE"
	if grep -Fxq 'include ./ci-prebuilt.mk' "$RUST_MAKEFILE"; then
		report "已注入预编译 Rust 工具链"
	else
		report "警告：注入失败，回落源码构建 Rust"
	fi
else
	report "警告：rust feed 没有 '$HOSTBUILD_ANCHOR' 锚点，回落源码构建"
fi

"$RUST_ROOT/bin/rustc" --version 2>&1 | tee -a "$REPORT"
report "使用 runner Rust $RUST_TOOLCHAIN 构建 $RUST_TARGET"
sha256sum "$RUST_MAKEFILE" >> "$REPORT"

log "Rust 预编译工具链就绪：$RUST_ROOT"
