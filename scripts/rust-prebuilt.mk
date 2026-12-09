# SPDX-License-Identifier: GPL-2.0-only
# 让 OpenWrt 沿用正常的 host stamp 流程，但跳过源码下载与 bootstrap。
#
# 由 scripts/prepare-rust.sh 注入到 feeds/packages/lang/rust/ci-prebuilt.mk，
# 并在 rust/Makefile 的 $(eval $(call HostBuild)) 之前 include。
# CI_RUST_ROOT 由 prepare-rust.sh 写入（runner 上 rustup 的 sysroot）。

PKG_SOURCE:=
PKG_SOURCE_URL:=

define Host/Prepare
endef

define Host/Configure
endef

define Host/Compile
	"$(CI_RUST_ROOT)/bin/rustc" --version
endef

define Host/Install
	$(INSTALL_DIR) $(STAGING_DIR)/host/bin
	ln -sfn "$(CI_RUST_ROOT)/bin/cargo" "$(STAGING_DIR)/host/bin/cargo"
	ln -sfn "$(CI_RUST_ROOT)/bin/rustc" "$(STAGING_DIR)/host/bin/rustc"
	ln -sfn "$(CI_RUST_ROOT)/bin/rustdoc" "$(STAGING_DIR)/host/bin/rustdoc"
endef

define Host/Uninstall
	rm -f $(addprefix $(STAGING_DIR)/host/bin/,cargo rustc rustdoc)
endef
