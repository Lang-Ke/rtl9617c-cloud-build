#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# 校验 make defconfig 之后的最终 .config：
#   1. 目标 / 子目标 / 设备符号是否与请求一致
#   2. 设备档位自带的核心包是否被选中
#   3. qos v1 与 qos v2 互斥（同时选中会导致运行期冲突）
#   4. 配置片段里声明的每个符号是否真的生效（defconfig 静默丢弃 = 拼写或依赖错误）
#
# 环境变量：DEVICE / PROFILE / EXTRA_CONFIG / WORKDIR / ARTIFACT_DIR

set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

ROOT="$(repo_root)"
DEVICE="${DEVICE:?必须指定 DEVICE}"
PROFILE="${PROFILE:-standard}"
EXTRA_CONFIG="${EXTRA_CONFIG:-}"
WORKDIR="${WORKDIR:-$PWD/openwrt}"
ARTIFACT_DIR="${ARTIFACT_DIR:-$PWD/artifacts}"

[ -f "$WORKDIR/.config" ] || die "找不到 $WORKDIR/.config（先运行 scripts/make-config.sh）"

log "校验最终 .config（device=$DEVICE profile=$PROFILE）"

mapfile -t PROFILE_CHAIN < <(resolve_profile_chain "$PROFILE")

FRAGMENTS=(
	"$ROOT/config/target.config"
	"$ROOT/config/devices/$DEVICE.config"
)
for p in "${PROFILE_CHAIN[@]}"; do
	FRAGMENTS+=("$ROOT/config/profiles/$p.config")
done
if [ -n "$EXTRA_CONFIG" ]; then
	FRAGMENTS+=("$EXTRA_CONFIG")
fi

python3 - "$WORKDIR/.config" "$DEVICE" "${FRAGMENTS[@]}" <<'PY'
import re
import sys

final_path, device = sys.argv[1], sys.argv[2]
fragments = sys.argv[3:]

UNSET_RE = re.compile(r"^# (CONFIG_[A-Za-z0-9_.-]+) is not set$")
SET_RE = re.compile(r"^(CONFIG_[A-Za-z0-9_.-]+)=(.*)$")


def parse(path):
    out = {}
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            s = raw.strip()
            if not s:
                continue
            m = UNSET_RE.match(s)
            if m:
                out[m.group(1)] = None  # 明确要求不选中
                continue
            if s.startswith("#"):
                continue
            m = SET_RE.match(s)
            if m:
                out[m.group(1)] = m.group(2)
    return out


final = parse(final_path)
errors, warnings = [], []

# 1) 目标与设备
required = {
    "CONFIG_TARGET_rtl9617c": "y",
    "CONFIG_TARGET_rtl9617c_generic": "y",
    f"CONFIG_TARGET_rtl9617c_generic_DEVICE_{device}": "y",
}
for key, want in required.items():
    got = final.get(key, "<缺失>")
    if got != want:
        errors.append(f"目标符号不符：{key} 期望 {want}，实际 {got}")

# 2) 所有设备档位共有的核心包（来自 target/linux/rtl9617c/image/Makefile 的 RTL9617C_COMMON_PACKAGES）
core_pkgs = ["omcproxy", "rtl9617c-pon-control", "rtl9617c-pe-offload", "kmod-rtl9617c-pe"]
for pkg in core_pkgs:
    key = f"CONFIG_PACKAGE_{pkg}"
    if final.get(key) not in ("y", "m"):
        errors.append(f"核心包未选中：{pkg}（实际 {final.get(key, '<缺失>')}）")

# 3) qos v1 / v2 互斥
v1 = final.get("CONFIG_PACKAGE_luci-app-rtl9617c-qos")
v2 = final.get("CONFIG_PACKAGE_luci-app-rtl9617c-qos-v2")
if v1 in ("y", "m") and v2 in ("y", "m"):
    errors.append("luci-app-rtl9617c-qos 与 luci-app-rtl9617c-qos-v2 同时启用，二者互斥")

# 4) 片段声明是否生效
requested = {}
for frag in fragments:
    for key, val in parse(frag).items():
        requested[key] = (val, frag)

for key, (want, frag) in requested.items():
    got = final.get(key, "<缺失>")
    if want is None:
        if got in ("y", "m"):
            errors.append(f"{key} 要求不选中，但最终为 {got}（来源 {frag}）")
        continue
    if got == "<缺失>":
        errors.append(f"{key} 被 defconfig 丢弃（请求 {want}，来源 {frag}）")
    elif got != want:
        # 包从 y 降级为 m 属于可接受的依赖协商
        if want == "y" and got == "m" and key.startswith("CONFIG_PACKAGE_"):
            warnings.append(f"{key} 由 y 降级为 m（来源 {frag}）")
        else:
            errors.append(f"{key} 期望 {want}，实际 {got}（来源 {frag}）")

selected = sorted(
    k[len("CONFIG_PACKAGE_"):]
    for k, v in final.items()
    if v in ("y", "m") and k.startswith("CONFIG_PACKAGE_")
    and ("rtl9617c" in k or "fttr" in k or "tyfza1" in k)
)

print("  已选中的 RTL9617C / FTTR 相关包：")
for name in selected:
    print(f"    - {name}")

for w in warnings:
    print(f"  [WARN] {w}", file=sys.stderr)

if errors:
    print("  配置校验失败：", file=sys.stderr)
    for e in errors:
        print(f"    [ERROR] {e}", file=sys.stderr)
    sys.exit(1)

print("  配置校验通过")
PY

log "校验完成"
