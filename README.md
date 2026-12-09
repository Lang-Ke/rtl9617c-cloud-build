# rtl9617c-cloud-build

**Realtek RTL9617C (Taurus) 的 ImmortalWrt 固件云编译项目** —— 基于 GitHub Actions，
一键为 8 款已支持机型产出可升级固件，并把「主树 / 软件包源 / 子模块」的来源与最终配置完整归档。

| 角色 | 仓库 | 说明 |
| :--- | :--- | :--- |
| 主树（源码） | [crysister/rtl9617c-immortalwrt](https://github.com/crysister/rtl9617c-immortalwrt) | ImmortalWrt 维护树，`master` 分支，Linux 6.18，含 `target/linux/rtl9617c` |
| 软件包源（feed） | [crysister/rtl9617c-packages](https://github.com/crysister/rtl9617c-packages) | OpenWrt / ImmortalWrt 双平台共用，10 个 Git 子模块 |
| 云编译（本仓库） | 本仓库 | 只放「配置 + 脚本 + 工作流」，**不存放任何源码或固件** |

设计原则：**云上编的与本地编的是同一套流程**。`scripts/build.sh` 是唯一编排入口，
GitHub Actions 只是把它拆成可见的步骤并加上缓存。

---

## 快速开始

### 1. 在 GitHub 上云编译

1. Fork 本仓库到自己的账号（或直接在本仓库触发）。
2. 进入 **Actions → Firmware Cloud Build → Run workflow**。
3. 选择设备（`all` = 全部 8 款）、档位（`standard` / `full`），点击运行。
4. 构建完成后，在本次运行页面的 **Artifacts** 下载 `firmware-<设备>`。

| 参数 | 默认 | 说明 |
| :--- | :--- | :--- |
| `device` | `all` | 设备 id，见 `config/devices/`；可填 `all` |
| `profile` | `standard` | `standard` 日常出包：LuCI 简体中文界面 + PON / PE / QoS v2 面板 + 运维工具；`full` 在其基础上追加 FTTR 全光组网与 FXS 语音 |
| `src_branch` | `master` | 主树分支 |
| `src_commit` | 空 | 固定主树 commit（40 位 sha） |
| `feed_ref` | 空 | 覆盖 rtl9617c feed 的分支或 sha；留空则沿用主树 `feeds.conf.default` |
| `apply_luci_patches` | `false` | 应用 feed 自带的 LuCI 系统总览补丁 |
| `collect_packages` | `false` | 额外收集 ipk 仓库（自建 opkg 源用） |

其他触发方式：

- **定时**：每周一 03:00（UTC+8）自动构建全部设备。
- **跨仓库联动**：主树 / feed 仓库可用 `repository_dispatch`（事件类型 `firmware-build`）触发，
  `client_payload` 支持与上表同名的字段。
- **发布到 Releases**：进入 **Actions → Release Firmware → Run workflow**，填入标签名（如 `v1.0.0`）
  即可构建并发布；标签不存在时会自动在当前提交上创建。也可以直接推送 `v*` 标签触发。
  产物会带上校验和、刷机说明与源码 commit 清单。

### 2. 本地复现（Docker，推荐）

```bash
docker build -t rtl9617c-build -f docker/Dockerfile .

docker run --rm -it -v "$PWD:/work" -w /work rtl9617c-build \
  bash -lc 'DEVICE=youhua_pt1500_h10_2p5g PROFILE=standard bash scripts/build.sh'
```

### 3. 本地复现（Ubuntu 24.04 裸机）

```bash
sudo bash scripts/host-deps.sh          # 装依赖（clang/lld/llvm + rustup musl target）
DEVICE=tianyi_tyfza1_4ge PROFILE=full bash scripts/build.sh
```

> OpenWrt 构建**禁止以 root 执行**，`host-deps.sh` 只装包，不切换用户。

---

## 产物

每个设备一个目录 `artifacts/firmware/<device>/`：

| 文件 | 说明 |
| :--- | :--- |
| `*-squashfs-sysupgrade.itb` | 常规升级固件（Web / sysupgrade） |
| `*-recovery.itb` | initramfs 恢复镜像（TFTP / 救砖） |
| `sha256sums.txt` | 全部产物的 SHA256 |
| `manifest.json` | 设备、档位、来源 commit、文件大小与哈希 |
| `diffconfig-<device>.config` | 最终生效配置，可直接复现 |
| `source-manifest.json` | 主树 / feed / 10 个子模块的 commit |
| `build.log` | 完整编译日志 |

---

## 目录结构

```
config/
  target.config              目标基线（所有档位与设备共用）
  profiles/                  档位：standard / full（full 通过 .inherit 继承 standard）
  devices/                   8 个设备片段（设备选择符号 + 机型专属包）
scripts/
  build.sh                   编排入口（本地与 CI 共用）
  host-deps.sh               宿主依赖
  prepare-source.sh          克隆主树 / 覆盖 feed / 更新安装 feeds / 校验子模块
  make-config.sh             组装 .config + defconfig + 归档 diffconfig
  verify-config.sh           校验目标符号、核心包、互斥关系与片段生效情况
  collect.sh                 收集产物、生成校验和与 manifest
  prepare-rust.sh            用 runner 的 rustup 工具链替代源码构建 rust/host
  rust-prebuilt.mk           注入到 rust feed 的 make 片段（跳过 bootstrap）
  prepare-release.py         多设备产物扁平化 + 汇总校验和 + 发布说明
  lint-config.py             配置片段语法与结构校验
  check-devices.sh           设备片段与主树 image/Makefile 一致性校验
  check-packages.sh          配置引用的 feed 包名有效性校验
.github/workflows/
  build.yml                  云编译入口（参数解析 + 设备矩阵）
  build-core.yml             单设备可复用构建核心（依赖/源码/配置/编译/收集）
  release.yml                发布到 GitHub Releases（标签或手动触发）
  lint.yml                   PR 门禁（秒级）
docker/Dockerfile            可复现构建镜像
drop-in/                     可直接拷进主树 / feed 仓库的门禁与自动化物料
docs/                        协作框架与使用文档
```

---

## 文档

| 文档 | 内容 |
| :--- | :--- |
| [01-协作与开发框架](docs/01-协作与开发框架.md) | 仓库职责边界、分支模型、变更流、CI 门禁、发布与协作规范 |
| [02-云编译使用手册](docs/02-云编译使用手册.md) | 触发方式、参数、缓存、耗时、本地复现、自托管 runner |
| [03-配置与包选择](docs/03-配置与包选择.md) | 三层配置优先级、档位继承、互斥规则、如何新增设备与包 |
| [04-排错手册](docs/04-排错手册.md) | 常见失败现象 → 原因 → 处理办法 |

---

## 许可

本仓库的脚本与工作流以 GPL-2.0-only 发布，与主树及 feed 保持一致。
固件产物由各自上游组件的许可证约束。
