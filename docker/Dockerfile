# SPDX-License-Identifier: GPL-2.0-only
# 可复现的本地 / 自托管 runner 构建镜像。
#
# 用法：
#   docker build -t rtl9617c-build -f docker/Dockerfile .
#   docker run --rm -it -v "$PWD:/work" -w /work rtl9617c-build \
#     bash -lc 'DEVICE=youhua_pt1500_h10_2p5g PROFILE=standard bash scripts/build.sh'
#
# 说明：OpenWrt 构建禁止以 root 执行，因此镜像内创建了非特权用户 builder。
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    USER=builder \
    HOME=/home/builder \
    PATH=/home/builder/.cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git sudo \
    && rm -rf /var/lib/apt/lists/*

# 非特权构建用户
RUN useradd -m -u 1000 -s /bin/bash builder \
    && echo 'builder ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/builder \
    && chmod 0440 /etc/sudoers.d/builder

COPY --chown=builder:builder scripts/ /work/scripts/
COPY --chown=builder:builder config/ /work/config/

USER builder
WORKDIR /work

# 预装宿主依赖（含 clang/lld/llvm 与 rustup + aarch64-unknown-linux-musl）
RUN bash /work/scripts/host-deps.sh

CMD ["bash"]
