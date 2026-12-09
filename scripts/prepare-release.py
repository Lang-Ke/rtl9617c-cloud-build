#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""把各设备的固件产物整理成可上传到 GitHub Release 的扁平清单。

背景：GitHub Release 资产不支持目录层级，而每台设备的产物目录里都有同名文件
（sha256sums.txt / manifest.json / source-manifest.json / build.log）。
若直接合并目录，这些文件会互相覆盖，只剩最后一份 —— 因此这里按设备重命名后再扁平化。

用法：
    python3 scripts/prepare-release.py <dist 目录> <输出目录> <tag> <profile>

输入：  dist/firmware-<device>/...      （actions/download-artifact 未合并时的结构）
输出：  <输出目录>/<扁平化后的文件>
        <输出目录>/SHA256SUMS.txt        （全部资产校验和，可直接 sha256sum -c）
        <输出目录>/notes.md              （Release 说明）
"""
from __future__ import annotations

import hashlib
import os
import shutil
import sys

# 已含设备名、无需再加前缀的文件名模式
DEVICE_INFIX = ("-sysupgrade.itb", "-recovery.itb", "-initramfs.itb")


def sha256_of(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def flatten_name(device: str, rel: str) -> str:
    """把设备目录内的相对路径转成扁平的资产名。"""
    base = os.path.basename(rel)
    if device in base:
        return base
    parent = os.path.dirname(rel)
    if parent:
        return f"{device}-{parent.replace(os.sep, '-')}-{base}"
    return f"{device}-{base}"


def main() -> int:
    if len(sys.argv) != 5:
        print(__doc__, file=sys.stderr)
        return 2

    dist, out_dir, tag, profile = sys.argv[1:5]
    if not os.path.isdir(dist):
        print(f"找不到输入目录：{dist}", file=sys.stderr)
        return 1

    devices = sorted(
        d for d in os.listdir(dist) if os.path.isdir(os.path.join(dist, d))
    )
    if not devices:
        print(f"{dist} 下没有设备目录（download-artifact 是否误用了 merge-multiple？）", file=sys.stderr)
        return 1

    os.makedirs(out_dir, exist_ok=True)

    # 设备 -> [(资产名, sha256)]
    per_device: dict[str, list[tuple[str, str]]] = {}
    for d in devices:
        device = d[len("firmware-"):] if d.startswith("firmware-") else d
        root = os.path.join(dist, d)
        entries: list[tuple[str, str]] = []
        for dirpath, _dirnames, filenames in os.walk(root):
            for fn in sorted(filenames):
                src = os.path.join(dirpath, fn)
                rel = os.path.relpath(src, root)
                asset = flatten_name(device, rel)
                dst = os.path.join(out_dir, asset)
                if os.path.exists(dst):
                    print(f"资产名冲突：{asset}", file=sys.stderr)
                    return 1
                shutil.copyfile(src, dst)
                entries.append((asset, sha256_of(dst)))
        if not entries:
            print(f"{d} 目录为空", file=sys.stderr)
            return 1
        per_device[device] = sorted(entries)

    # 汇总校验和（按最终资产名，下载到同一目录后可直接 sha256sum -c）
    all_entries = [e for dev in sorted(per_device) for e in per_device[dev]]
    sums_path = os.path.join(out_dir, "SHA256SUMS.txt")
    with open(sums_path, "w", encoding="utf-8", newline="\n") as fh:
        for name, digest in sorted(all_entries):
            fh.write(f"{digest}  {name}\n")

    # Release 说明
    profile_desc = (
        "`full` —— 在 standard 基础上追加 FTTR 全光组网与 FXS 语音"
        if profile == "full"
        else "`standard` —— LuCI 简体中文界面 + PON / PE / QoS v2 面板 + 运维工具"
    )
    lines: list[str] = []
    add = lines.append
    add(f"## 固件发布 {tag}")
    add("")
    add("### 构建来源")
    add("")
    add("- 主树：[crysister/rtl9617c-immortalwrt](https://github.com/crysister/rtl9617c-immortalwrt)（master）")
    add("- 软件包源：[crysister/rtl9617c-packages](https://github.com/crysister/rtl9617c-packages)")
    add(f"- 配置档位：{profile_desc}")
    add(f"- 设备数量：{len(per_device)}")
    add("")
    add("### 刷机说明")
    add("")
    add("| 文件 | 用途 |")
    add("| :--- | :--- |")
    add("| `*-squashfs-sysupgrade.itb` | 常规升级（Web 界面 / `sysupgrade`） |")
    add("| `*-initramfs-recovery.itb` | 恢复镜像（TFTP 刷机 / 救砖） |")
    add("")
    add("### 产物清单")
    add("")
    add("| 设备 | 文件 | 大小 | SHA256 |")
    add("| :--- | :--- | :--- | :--- |")
    for device in sorted(per_device):
        for name, digest in per_device[device]:
            size = os.path.getsize(os.path.join(out_dir, name))
            add(f"| `{device}` | `{name}` | {size / 1024 / 1024:.2f} MiB | `{digest}` |")
    add("")
    add("### 附带文件")
    add("")
    add("- `SHA256SUMS.txt` —— 全部资产的校验和。把所有文件下载到同一目录后执行 `sha256sum -c SHA256SUMS.txt` 即可逐一校验。")
    add("- `<设备>-sha256sums.txt` —— 该设备目录内原始校验和清单。")
    add("- `<设备>-diffconfig.config` —— 最终生效的配置差异（可复现构建）。")
    add("- `<设备>-source-manifest.json` —— 主树 / feed / 各子模块的确切 commit。")
    add("- `<设备>-manifest.json` —— 该设备全部产物的大小与校验和。")
    add("- `<设备>-defconfig.log` / `<设备>-build.log` —— 配置与编译日志。")
    add("")

    notes_path = os.path.join(out_dir, "notes.md")
    with open(notes_path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines))

    total = sum(os.path.getsize(os.path.join(out_dir, n)) for n, _ in all_entries)
    print(f"设备 {len(per_device)} 台，资产 {len(all_entries)} 个，合计 {total / 1024 / 1024:.2f} MiB")
    print(f"输出目录：{out_dir}")
    print(f"说明文件：{notes_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
