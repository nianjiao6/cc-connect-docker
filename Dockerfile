# cc-connect + Claude Code 容器镜像
# 路线与官方 Dev Container 一致:node 基座 + npm 装 claude;另下 cc-connect Linux 二进制。
# 多架构:BuildKit 自动提供 TARGETARCH(Apple Silicon=arm64,Intel=amd64)。
#
# 用 node:22 完整版(非 slim):自带 git / curl / ca-certificates,
# 无需 apt(规避部分网络环境下代理软件劫持 apt 源的问题)。

FROM node:22-bookworm

# BuildKit 自动注入,无需手动传
ARG TARGETARCH
# 固定 cc-connect 版本以保证可复现(升级时改这里)
ARG CC_CONNECT_VERSION=v1.3.4

# git / curl / ca-certificates 由 node:22 完整版自带,无需 apt。
# ripgrep 非硬需求:claude 无 rg 时自动退化为内置搜索。

# 安装 Claude Code(最新版)
RUN npm install -g @anthropic-ai/claude-code \
    && npm cache clean --force

# 下载 cc-connect 对应架构的 Linux 二进制
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) CC_ARCH="amd64" ;; \
        arm64) CC_ARCH="arm64" ;; \
        *) echo "unsupported arch: ${TARGETARCH}" && exit 1 ;; \
    esac; \
    curl -fL -o /usr/local/bin/cc-connect \
        "https://github.com/chenhg5/cc-connect/releases/download/${CC_CONNECT_VERSION}/cc-connect-${CC_CONNECT_VERSION}-linux-${CC_ARCH}"; \
    chmod +x /usr/local/bin/cc-connect; \
    /usr/local/bin/cc-connect --version

# 建非 root 用户;uid=1001 避免与 node 基座自带的 node(uid=1000)冲突
RUN useradd -m -u 1001 -s /bin/bash claude

USER claude
ENV HOME=/home/claude

# 预建运行时状态目录(挂载点的父目录需存在;状态本身留在容器内)
RUN mkdir -p /home/claude/.claude /home/claude/.cc-connect

# 预写最小 ~/.claude.json,跳过首次引导/信任对话(子进程模式下避免卡交互)
RUN printf '%s\n' '{' \
    '  "hasCompletedOnboarding": true,' \
    '  "hasTrustDialogAccepted": true,' \
    '  "bypassPermissionsModeAccepted": true,' \
    '  "projects": {}' \
    '}' > /home/claude/.claude.json

WORKDIR /workspace

# cc-connect 默认读 ~/.cc-connect/config.toml(由 compose 只读挂入)
ENTRYPOINT ["cc-connect"]
