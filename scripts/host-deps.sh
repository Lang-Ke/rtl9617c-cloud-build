#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# 安装 ImmortalWrt 云编译所需的宿主依赖（Ubuntu / Debian）。
#
# 覆盖三类需求：
#   1. OpenWrt/ImmortalWrt 通用构建依赖
#   2. PE 裸机固件（pe-offload.bin / pe-radio.bin）所需的 clang / ld.lld / llvm-objcopy / llvm-objdump
#   3. rtl9617c-pon-control 所需的 Rust cargo + aarch64-unknown-linux-musl target
#
# 注意：OpenWrt 构建禁止以 root 身份执行，本脚本只负责装包，不负责切换用户。

set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

if [ "$(id -u)" -eq 0 ]; then
	SUDO=""
else
	need_cmd sudo
	SUDO="sudo"
fi

if ! command -v apt-get >/dev/null 2>&1; then
	die "本脚本仅支持 Debian/Ubuntu；其他发行版请参考 docs/02-云编译使用手册.md 手动安装依赖"
fi

APT_PKGS=(
	ack antlr3 asciidoc autoconf automake autopoint binutils bison build-essential
	bzip2 ccache clang cmake cpio curl device-tree-compiler ecj fastjar file flex
	gawk gettext git gnutls-dev gperf haveged help2man intltool libelf-dev
	libglib2.0-dev libgmp3-dev libjson-c-dev libltdl-dev libmpc-dev libmpfr-dev
	libncurses-dev libpython3-dev libreadline-dev libssl-dev libtool libyaml-dev
	libz-dev lld llvm lrzsz mkisofs ninja-build p7zip p7zip-full patch pkgconf
	python3 python3-pip python3-ply python3-docutils python3-pyelftools qemu-utils
	re2c rsync scons squashfs-tools subversion swig texinfo uglifyjs upx-ucl unzip
	wget xmlto xxd zlib1g-dev zstd
)

log "安装 APT 依赖（${#APT_PKGS[@]} 个包）"
export DEBIAN_FRONTEND=noninteractive
$SUDO apt-get update -qq
$SUDO apt-get install -y -qq --no-install-recommends "${APT_PKGS[@]}"

log "校验 PE 固件工具链（clang / ld.lld / llvm-objcopy / llvm-objdump）"
CLANG_BIN="$(pick_cmd clang-19 clang-18 clang-17 clang)" || die "未找到 clang"
LLD_BIN="$(pick_cmd ld.lld-19 ld.lld-18 ld.lld-17 ld.lld)" || die "未找到 ld.lld"
OBJCOPY_BIN="$(pick_cmd llvm-objcopy-19 llvm-objcopy-18 llvm-objcopy-17 llvm-objcopy)" || die "未找到 llvm-objcopy"
OBJDUMP_BIN="$(pick_cmd llvm-objdump-19 llvm-objdump-18 llvm-objdump-17 llvm-objdump)" || die "未找到 llvm-objdump"
need_cmd python3
log "  clang        = $CLANG_BIN ($("$CLANG_BIN" --version | head -n1))"
log "  ld.lld       = $LLD_BIN"
log "  llvm-objcopy = $OBJCOPY_BIN"
log "  llvm-objdump = $OBJDUMP_BIN"

# rtl9617c-pon-control 的 Makefile 依次在 staging_dir/hostpkg、~/.cargo/bin、PATH 中查找 cargo。
# 云编译默认不构建 rust/host（仅在启用 FTTR 全家桶时才会），因此这里装 rustup 兜底。
if ! command -v cargo >/dev/null 2>&1 && [ ! -x "$HOME/.cargo/bin/cargo" ]; then
	log "安装 rustup（stable, minimal profile）"
	curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable
fi
export PATH="$HOME/.cargo/bin:$PATH"
need_cmd cargo
need_cmd rustup
log "添加 Rust 交叉目标 aarch64-unknown-linux-musl"
rustup target add aarch64-unknown-linux-musl
log "  cargo = $(cargo --version)，rustc = $(rustc --version)"

# ccache 缓存目录大小上限，避免 Actions 缓存体积失控
if command -v ccache >/dev/null 2>&1; then
	ccache -M "${CCACHE_MAXSIZE:-4G}" >/dev/null 2>&1 || true
	log "  ccache = $(ccache --version | head -n1)，max size = ${CCACHE_MAXSIZE:-4G}"
fi

log "宿主依赖就绪"
