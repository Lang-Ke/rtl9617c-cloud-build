#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""校验 config/ 下所有配置片段的语法与结构。

错误（阻断 CI）：
  1. 非法 kconfig 片段语法
  2. 同一文件内同一符号取值冲突
  3. 设备选择符号出现在非设备层，或与文件名不一致
  4. 档位继承链（<profile>.inherit）引用不存在的档位或出现环
  5. 缺少 target.config / 没有任何档位或设备片段

告警（不阻断）：
  跨文件同名符号取值不同 —— 设计上“后片段覆盖前片段”，仅提示核对是否符合预期。
"""
from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CONFIG_DIR = ROOT / "config"
PROFILE_DIR = CONFIG_DIR / "profiles"

UNSET_RE = re.compile(r"^# (CONFIG_[A-Za-z0-9_.-]+) is not set$")
SET_RE = re.compile(r'^(CONFIG_[A-Za-z0-9_.-]+)=(y|m|n|[0-9]+|"[^"\n]*")$')
DEVICE_KEY_RE = re.compile(r"^CONFIG_TARGET_rtl9617c_generic_DEVICE_([A-Za-z0-9_]+)$")
TARGET_KEY_RE = re.compile(r"^CONFIG_TARGET_(rtl9617c|rtl9617c_generic)$")

errors: list[str] = []
warnings: list[str] = []
global_seen: dict[str, tuple[str | None, str]] = {}


def parse_line(line: str) -> tuple[str, str | None] | None:
    m = UNSET_RE.match(line)
    if m:
        return m.group(1), None
    m = SET_RE.match(line)
    if m:
        return m.group(1), m.group(2)
    return None


def check_file(path: pathlib.Path, layer: str) -> None:
    rel = path.relative_to(ROOT)
    local: dict[str, str | None] = {}

    for lineno, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        line = raw.strip()
        if not line:
            continue
        if line.startswith("#") and not UNSET_RE.match(line):
            continue

        parsed = parse_line(line)
        if parsed is None:
            errors.append(f"{rel}:{lineno}: 非法语法 -> {line!r}")
            continue
        key, value = parsed

        dev = DEVICE_KEY_RE.match(key)
        if dev:
            if layer != "device":
                errors.append(f"{rel}:{lineno}: 设备选择符号不应出现在 {layer} 层 -> {key}")
            elif dev.group(1) != path.stem:
                errors.append(f"{rel}:{lineno}: 设备符号 {dev.group(1)} 与文件名 {path.stem} 不一致")
        if TARGET_KEY_RE.match(key) and layer != "target":
            warnings.append(f"{rel}:{lineno}: 目标符号出现在 {layer} 层，通常应放在 config/target.config")

        if key in local and local[key] != value:
            errors.append(f"{rel}:{lineno}: {key} 在同一文件内取值冲突（{local[key]!r} vs {value!r}）")
        local[key] = value

        prev = global_seen.get(key)
        if prev and prev[0] != value:
            warnings.append(
                f"{key} 在 {prev[1]} 取 {prev[0]!r}，在 {rel} 取 {value!r}（按片段顺序后者生效）"
            )
        global_seen[key] = (value, str(rel))


def check_inherit() -> None:
    for inherit in sorted(PROFILE_DIR.glob("*.inherit")):
        rel = inherit.relative_to(ROOT)
        bases = []
        for lineno, raw in enumerate(inherit.read_text(encoding="utf-8").splitlines(), start=1):
            base = raw.split("#", 1)[0].strip()
            if not base:
                continue
            if not (PROFILE_DIR / f"{base}.config").is_file():
                errors.append(f"{rel}:{lineno}: 继承了不存在的档位 {base}")
            bases.append(base)
        if inherit.stem in bases:
            errors.append(f"{rel}: 档位不能继承自身")


def check_cycles() -> None:
    def chain(name: str, stack: list[str]) -> None:
        if name in stack:
            errors.append(f"档位继承链存在环：{' -> '.join(stack + [name])}")
            return
        inherit = PROFILE_DIR / f"{name}.inherit"
        if not inherit.is_file():
            return
        for raw in inherit.read_text(encoding="utf-8").splitlines():
            base = raw.split("#", 1)[0].strip()
            if base:
                chain(base, stack + [name])

    for cfg in sorted(PROFILE_DIR.glob("*.config")):
        chain(cfg.stem, [])


def main() -> int:
    target = CONFIG_DIR / "target.config"
    if not target.is_file():
        errors.append("缺少 config/target.config")
    else:
        check_file(target, "target")

    profiles = sorted(PROFILE_DIR.glob("*.config"))
    if not profiles:
        errors.append("config/profiles/ 下没有任何档位")
    for p in profiles:
        check_file(p, "profile")

    devices = sorted((CONFIG_DIR / "devices").glob("*.config"))
    if not devices:
        errors.append("config/devices/ 下没有任何设备片段")
    for d in devices:
        check_file(d, "device")

    check_inherit()
    check_cycles()

    for w in warnings:
        print(f"[WARN] {w}", file=sys.stderr)
    if errors:
        for e in errors:
            print(f"[ERROR] {e}", file=sys.stderr)
        print(f"配置片段校验失败：{len(errors)} 处问题", file=sys.stderr)
        return 1

    print(f"配置片段校验通过：{len(profiles)} 个档位，{len(devices)} 个设备，{len(warnings)} 条覆盖提示")
    return 0


if __name__ == "__main__":
    sys.exit(main())
