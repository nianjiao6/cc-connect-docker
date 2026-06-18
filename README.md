# cc-connect-docker

通过 Docker 容器隔离运行 [cc-connect](https://github.com/chenhg5/cc-connect) + [Claude Code](https://github.com/anthropics/claude-code),把 AI coding agent 安全地桥接到 Telegram。

从手机上指挥 Claude Code 干活,同时把它的文件系统访问**牢牢限制在一个工作目录里**——它碰不到你机器的其他部分,也改不了自己的配置。模型可对接任意 Anthropic 兼容端点(官方 API 或第三方中转)。

```
  📱 Telegram  ──►  Telegram Cloud  ──(Long Polling)──►  ┌─────────────────────────┐
                                                          │  Docker 容器             │
                                                          │  cc-connect ──► claude  │
                                                          │       │                 │
  📱 Telegram  ◄──  Telegram Cloud  ◄───────────────────  │       ▼                 │
                                                          │  /workspace (你的代码)   │
                                                          └───────────┬─────────────┘
                                                                      │ HTTPS
                                                                      ▼
                                                       Anthropic 兼容端点(官方 / 中转)
```

- **无需公网 IP**:Telegram 走 Long Polling,本机不开端口、不做内网穿透。
- **模型无关**:对接 Anthropic 官方,或智谱 GLM / 其他 Anthropic 兼容中转,改 `.env` 即可。
- **强隔离**:agent 只能读写挂载的工作区;配置只读且在工作区之外;token 不落地成可改文件。

---

## 安全模型

这套方案的核心价值是**隔离一个能远程执行命令的 agent**。明确它能防什么、不能防什么:

| 威胁 | 是否防住 | 机制 |
|---|:---:|---|
| agent 读写宿主机其他目录(`~/.ssh`、其他项目) | ✅ | 容器只挂一个工作目录 |
| agent 篡改配置注入 hook 后门 / 自我提权 | ✅ | 配置在工作区外 + 只读挂载 |
| token 被 agent 持久化到可改文件 | ✅ | token 走容器环境变量,无落地文件可改 |
| agent 跑飞吃满资源 | ✅ | `mem_limit` / `cpus` 限制 |
| 容器内进程提权(setuid 等) | ✅ | `cap_drop: ALL` + `no-new-privileges` |
| token 暴露给 agent 进程本身 | ❌(无法防) | token 必须喂给模型客户端才能调用 |

> 谁能控制 bot 由 `TELEGRAM_ALLOW_FROM` 白名单决定——**务必设成你自己的 Telegram 数字 ID**,否则任何人搜到你的 bot 都能控制容器。

---

## 快速开始

**前置**:已安装 Docker(含 Compose);一个 Telegram 账号。

```bash
git clone <this-repo> cc-connect-docker
cd cc-connect-docker

# 1) 填配置
cp .env.example .env
#    编辑 .env,至少填(变量都带 CCD_ 前缀):
#      CCD_WORKSPACE_DIR        要交给 Claude 的项目目录
#      CCD_TELEGRAM_BOT_TOKEN   @BotFather /newbot 拿到
#      CCD_TELEGRAM_ALLOW_FROM  你的 Telegram 数字 ID(@userinfobot 获取)
#      CCD_ANTHROPIC_AUTH_TOKEN / CCD_ANTHROPIC_BASE_URL / CCD_ANTHROPIC_MODEL

# 2) 构建并启动
docker compose build
docker compose up -d

# 3) 看日志确认连接
docker compose logs -f
#    预期:
#      cc-connect is running
#      telegram: connected bot=<your_bot>
#      platform ready
```

然后在 Telegram 找到你的 bot,点 **Start**,发条消息即可。

---

## 在 Telegram 里怎么用

直接发自然语言 = 给 Claude 提问。常用斜杠命令:

| 命令 | 作用 |
|---|---|
| `/new` | 开新会话 |
| `/stop` | 中止当前任务 |
| `/mode` | 切权限模式(`default` / `acceptEdits` / `auto` / `plan` / `yolo`) |
| `/help` | 全部命令 |

agent 请求权限时,回复:`允许` / `拒绝` / `允许所有`(或 `allow` / `deny` / `allow all`)。

### Skills

把项目级 skill 放到 `CCD_WORKSPACE_DIR/.claude/skills/<name>/SKILL.md`,Claude Code 会自动加载,无需装插件。改动实时生效。

---

## 切换模型来源

改 `.env` 里这三个值,然后 `docker compose up -d` 重启:

```bash
# Anthropic 官方
CCD_ANTHROPIC_BASE_URL=https://api.anthropic.com
CCD_ANTHROPIC_MODEL=claude-sonnet-4-6
CCD_ANTHROPIC_AUTH_TOKEN=sk-ant-...

# 智谱 GLM(示例)
CCD_ANTHROPIC_BASE_URL=https://open.bigmodel.cn/api/anthropic
CCD_ANTHROPIC_MODEL=glm-5.2[1M]
CCD_ANTHROPIC_AUTH_TOKEN=<your-glm-key>
```

> 为什么变量带 `CCD_` 前缀:docker compose 的变量优先级是「宿主机 shell 环境变量 > `.env` 文件」。如果你本机 shell 里设过裸的 `ANTHROPIC_BASE_URL`(比如本地也跑 Claude Code 第三方中转),不加前缀会被它静默穿透覆盖,导致容器连错端点。`CCD_` 前缀隔离了这种冲突;compose 内部再把它映射回容器需要的标准变量名。

---

## 设计笔记 / 踩坑

实现中验证过的几个非显而易见的点:

- **基座用 `node:22`(完整版),不要 slim**。完整版自带 `git`/`curl`/`ca-certificates`,无需 `apt`。某些网络环境下代理软件(fake-ip 段)会劫持容器内 apt 的 HTTP 请求导致 build 失败——不依赖 apt 就绕开了。
- **必须预写最小 `~/.claude.json`**(`hasCompletedOnboarding`/`hasTrustDialogAccepted=true`)。否则 Claude Code 作为子进程启动时会卡在首次引导/信任对话。见 `Dockerfile`。
- **`config.toml` 顶层要显式设 `language`**。否则 cc-connect 启动时尝试把语言写回只读挂载的 config,刷 `device or resource busy` 错误。
- **secret 走环境变量,不进配置文件**。cc-connect 原生支持 config 里的 `${ENV}` 占位符替换;claude 直接读进程环境变量做模型鉴权。两份配置文件因此可安全提交。
- **第三方中转的鉴权**:`ANTHROPIC_AUTH_TOKEN` 走 `Bearer` 头,主流 Anthropic 兼容中转(含智谱 GLM)都接受。

---

## 常用命令

```bash
docker compose logs -f      # 看日志
docker compose restart      # 改 .env / 配置后重启
docker compose down         # 停止并移除容器
docker compose up -d        # 后台启动(restart: unless-stopped,Docker 重启后自动拉起)
```

升级 cc-connect:改 `Dockerfile` 里 `ARG CC_CONNECT_VERSION`,然后 `docker compose build --no-cache && docker compose up -d`。
升级 Claude Code:同样 `--no-cache` 重建(npm 拉最新)。

---

## 排错

| 现象 | 解法 |
|---|---|
| 没出现 `telegram: connected` | 机器连不上 Telegram。在 `.env` 设 `TELEGRAM_PROXY`,并取消 `config/cc-connect.toml` 里 `proxy` 那行注释 |
| bot 不回消息 | 确认 `TELEGRAM_ALLOW_FROM` 是你的数字 ID;cc-connect 启动后才收消息,先启动再发 |
| agent 写文件报 `Read-only file system` | 正常——配置挂载点本就只读,这是预期的隔离行为 |
| 模型报 `overloaded` / 长时间无回复 | 中转/上游过载,稍后重试;与本部署无关 |

---

## 致谢

- [cc-connect](https://github.com/chenhg5/cc-connect)(MIT)— IM 桥接守护进程
- [Claude Code](https://github.com/anthropics/claude-code) — Anthropic 官方 CLI

## License

MIT — 见 [LICENSE](./LICENSE)。
