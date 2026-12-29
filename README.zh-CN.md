# agy-ahp — Google Antigravity 与 ACP-to-AHP 协议桥接器 / 适配器（含 MoonBit AHP SDK）

[![CI](https://github.com/FixpointOfBeing/agy-ahp/actions/workflows/ci.yml/badge.svg)](https://github.com/FixpointOfBeing/agy-ahp/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[English](README.md) | 简体中文

**`agy-ahp`** 是一个基于 [MoonBit](https://www.moonbitlang.com/) 原生实现的轻量级 **ACP-to-AHP 桥接器 / 适配器（ACP AHP Bridge / Adapter / Adaptor）** 与可复用 **[Agent Host Protocol (AHP 1.2.0)](https://microsoft.github.io/agent-host-protocol/) SDK**，让 **VS Code Agents Window**（`code --agents`，通过 `chat.remoteAgentHosts`）可以直接连接 **Google Antigravity**（`agy acp`）或任意兼容 [Agent Client Protocol (ACP v1)](https://agentclientprotocol.com/) 的 AI 编程助手：

1. **开箱即用的 `agy-ahp` 桥接服务**：编译为单文件原生可执行程序（运行时零 Node.js / Python 依赖），将 stdio **ACP v1**（`agy acp`）实时桥接为 WebSocket **AHP 1.2.0**，完整支持流式对话、思考过程、双向工具权限审批、模型与工作模式切换及只读工作区浏览。
2. **可复用的 MoonBit AHP 1.2.0 SDK（`ahp` · `ahp_client` · `ahp_host` · `ahp_ws`）**：对标官方 Rust SDK（`ahp-types` · `ahp` · `ahp-ws`）的分层设计，提供零 I/O 强类型编解码与纯 Reducer、传输无关的异步 Client SDK、传输无关的异步 Host SDK（`TurnContext`）及 WebSocket 传输适配层，方便第三方 MoonBit 项目快速编写自己的 AHP 客户端或 Agent Host。

## 为什么使用 `agy-ahp`？

- **在 VS Code Agents 窗口中直连 Google Antigravity（`agy`）**：`agy acp` 采用命令行 stdio ACP 协议，而 VS Code 多会话 Agents 窗口采用 WebSocket AHP 协议；`agy-ahp` 通过后台常驻进程预热将新建会话延迟压至 ~115ms。
- **通用 ACP → AHP 适配器 / 网关**：默认适配 `agy acp`，也可通过 `--acp-cmd` / `--acp-arg` 无缝桥接任意其他兼容 ACP v1 的 CLI 编程助手。
- **MoonBit 生态首个 AHP 协议 SDK**：补齐官方 Rust / TypeScript / Go / Kotlin / Swift / .NET 之外的 MoonBit 客户端与服务端（`AhpHost`）开发套件。

## 实机演示

### 1. 真实 MoonBit 代码排障 + 交互式工具审批（`examples/vscode_launch` + `agy acp`）

Antigravity 读取工作区源码后，在运行 `moon test` 前弹出 VS Code 原生工具权限审批卡片（`Allow` / `Deny`），定位并修复 `lib.mbt` 的越界 Bug 后跑通全部单测；同时通过 `SessionModelInfo.maxContextWindow` 点亮右下角 VS Code 原生 **`1M`** 上下文窗口指示器。

![真实 MoonBit 代码排障与工具审批演示](docs/media/05-real-bugfix-demo.gif)

[高清 MP4](docs/media/05-real-bugfix-demo.mp4) · [工具审批截图](docs/media/05-real-bugfix-approval.png) · [修复验收截图](docs/media/05-real-bugfix-done.png)

### 2. 内置零 Token 命令 `/context` 与 `/quota`

在对话中直接输入 `/context` 查看当前上下文窗口占用（`used / size` 进度条与累计 Token），或输入 `/quota`（别名 `/usage`）调用 `agy usage --json` 渲染周额度 / 5 小时剩余额度表格，全程不消耗模型 Token。

![内置 /context 与 /quota 命令演示](docs/media/06-config-context-quota-demo.gif)

[高清 MP4](docs/media/06-config-context-quota-demo.mp4) · [`/context` 截图](docs/media/06-slash-context.png) · [`/quota` 截图](docs/media/06-slash-quota.png)

### 3. Google Antigravity 8 模型切换与工作区对话

![Google Antigravity 模型列表与工作区对话演示](docs/media/04-agy-acp-demo.gif)

[高清 MP4](docs/media/04-agy-acp-demo.mp4) · [模型选择器截图](docs/media/04-agy-acp-models.png) · [工作区对话截图](docs/media/04-agy-acp-chat.png)

### 4. 自定义 MoonBit AHP Host + 交互式工具审批（`examples/custom_host`）

基于 `@ahp_host.AhpHost` 用约 50 行 MoonBit 代码编写独立 Agent Host，直连 VS Code Agents Window 触发交互式审批。

![自定义 MoonBit AHP Host 交互式工具审批演示](docs/media/03-custom-host-tool-approval.gif)

[高清 MP4](docs/media/03-custom-host-tool-approval.mp4) · [审批弹窗截图](docs/media/03-custom-host-tool-approval.png) · [审批完成截图](docs/media/03-custom-host-approved.png)

## 架构与子包划分

```text
VS Code Agents Window / AHP Client
        │  JSON-RPC 2.0 over WebSocket (ws://127.0.0.1:18765/ahp)
        ▼
  agy-ahp (MoonBit)
    ├── ahp/          零 I/O 纯协议层：AHP 1.2.0 双向强类型（to_json + from_json）、错误码、SemVer 协商与纯 Reducers
    ├── ahp_client/   传输无关的异步 AHP 客户端 SDK
    ├── ahp_host/     传输无关的异步 AHP 服务端 Host SDK（TurnContext 自定义 Agent 接口、多端广播与只读资源 API）
    ├── ahp_ws/       WebSocket 传输适配层（客户端 with_ws_client 一行建连 + 服务端 AhpServer /healthz & /ahp）
    ├── rpc/          无网络依赖的 JSON-RPC 2.0 Endpoint（基于 @peer.Frames：内存 / stdio 按行流 / 自定义帧）
    ├── acp/          通用 ACP v1 stdio NDJSON 客户端（含双向工具权限请求）
    ├── bridge/       ACP v1 -> AhpHost 适配器（后台预热共享常驻 ACP 进程与多会话复用）
    └── cmd/main/     CLI 可执行入口（默认在 127.0.0.1:18765 对接 `agy acp`）
        │  JSON-RPC 2.0 over stdio NDJSON
        ▼
  agy acp (Google Antigravity / 任意 ACP v1 编程 Agent)
```

## 一键编译安装（`~/.local/bin/agy-ahp`）

前置环境：
- [MoonBit 工具链](https://www.moonbitlang.com/download/)（`moonc >= 1.0.0-rc3`）
- [Google Antigravity CLI](https://antigravity.google/)（`$PATH` 中存在已登录的 `agy`），或任意兼容 ACP v1 的 CLI Agent（`--mock` 或 `examples/client_demo` 不需要）
- `python3` / `python` *（可选，仅运行 `moon test` 中的模拟 ACP 子进程端到端测试或 `examples/fake_acp_agent.py` 时需要；日常运行桥接服务零 Python 依赖）*

运行安装脚本即可自动编译 Native Release 并原子安装至 `~/.local/bin/agy-ahp`：

```bash
./install.sh
```

或手动执行静态检查、单元测试与构建：

```bash
moon check --deny-warn
moon test
moon build --release cmd/main
```

## 连接 VS Code Agents Window

### 1. 启动服务

默认监听 **`127.0.0.1:18765/ahp`**，并在后台自动预热 `agy acp`：

```bash
agy-ahp
```

常用启动选项：

```bash
# 自定义端口并开启 Bearer / ?token= 鉴权
agy-ahp --port 18766 --token my-secret

# 运行内置离线流式 Mock Host（不启动外部子进程）
agy-ahp --mock

# 对接其他任意 ACP v1 编程 Agent
agy-ahp --acp-cmd my-acp-agent --acp-arg --stdio --provider my-agent --name "My ACP Agent"

# 允许只读浏览额外的工作区目录（可重复多次；默认仅允许启动时的当前工作目录）
agy-ahp --allow-dir ~/Workspace/project-a --allow-dir ~/Workspace/project-b

# 调试协议时显式开启原始 JSON-RPC 帧抓包日志（默认关闭）
agy-ahp --verbose

# 同时关闭连接生命周期日志
agy-ahp --quiet
```

| 参数 | 默认值 | 说明 |
|---|---|---|
| `--host <addr>` | `127.0.0.1` | TCP 监听地址 |
| `--port <port>` | `18765` | TCP 监听端口（传 `0` 自动分配空闲端口） |
| `--path <path>` | `/ahp` | WebSocket 路径 |
| `--token <token>` | *（无）* | 可选访问令牌（支持 `Authorization: Bearer <token>`、`?token=<token>` 或 VS Code 的 `?tkn=<token>`，常量时间比对） |
| `--allow-dir <path>` | *（启动时 cwd）* | 允许 `resource*` 接口只读浏览的工作区根目录（可重复；基于 `realpath` 防符号链接逃逸） |
| `--allow-origin <url>` | `vscode-file://vscode-app` | 额外允许连接的 WebSocket `Origin` 白名单（可重复；默认放行 VS Code Agents Window 的 `vscode-file://vscode-app` 与无 `Origin` 原生客户端） |
| `--acp-cmd <cmd>` | `agy` | 外部 ACP v1 可执行命令 |
| `--acp-arg <arg>` | `acp` *（仅默认命令时）* | 传递给 ACP 命令的参数（可重复多次） |
| `--auth-method <id>` | *（首个声明方式）* | 显式指定 ACP `authenticate` 的 `methodId` |
| `--provider <id>` | `antigravity` | AHP Agent Provider 标识 |
| `--name <name>` | `Antigravity` | 在 VS Code 中显示的 Agent 名称 |
| `--mock` | `false` | 使用内置流式 Mock Host，不拉起外部 ACP 进程 |
| `--verbose` | `false` | 开启原始 JSON-RPC 帧抓包日志（默认关闭，避免在终端泄露 Prompt 与工具数据） |
| `--quiet` | `false` | 同时关闭连接生命周期日志 |
| `-h`, `--help` | — | 显示帮助信息 |

### 本地安全边界说明

- **默认仅监听回环地址**：默认绑定 `127.0.0.1:18765`；若需跨机或经代理暴露，请务必配置 `--token` 并优先使用 `Authorization: Bearer <token>` 请求头（避免 `?token=` 进入代理访问日志）。
- **工作区路径收敛**：`resourceResolve` / `resourceList` / `resourceRead` 均先通过 `realpath` 解析真实路径并校验是否位于 `--allow-dir` 允许根目录内（默认仅限启动时的当前工作目录），越界或符号链接逃逸直接返回 `-32009 PermissionDenied`，且客户端无法通过 `createSession.workingDirectories` 扩大读取范围。
- **跨站 WebSocket 劫持（CSWSH）防护**：凡携带 `Origin` 请求头且不在白名单中的握手请求均返回 `403 Forbidden`（并记录拒绝日志），阻止本机任意浏览器网页（`http://` / `https://` / `null`）私连驱动 Agent；默认放行 VS Code Agents Window 桌面渲染进程（`vscode-file://vscode-app`）以及不带 `Origin` 的原生/CLI 客户端。
- **默认关闭原文抓包**：默认仅输出连接/会话生命周期日志，不会把 Prompt、工具参数或输出打印到终端，需要排查协议报文时再显式传入 `--verbose`。

### 2. 配置 VS Code

在 VS Code 的 `settings.json` 中添加远程 Agent Host（若启用了 `--token`，补充 `"connectionToken": "my-secret"`）：

```json
{
  "chat.remoteAgentHosts": [
    {
      "address": "127.0.0.1:18765/ahp",
      "name": "Antigravity (agy-ahp)"
    }
  ]
}
```

启动 VS Code Agents Window：

```bash
code --agents
# 或使用独立配置目录隔离测试：
code --agents --user-data-dir /tmp/vscode-agy-ahp
```

健康检查：

```bash
curl http://127.0.0.1:18765/healthz
# {"ok":true,"serverSeq":0}
```

---

## MoonBit AHP SDK 快速上手

在其他 MoonBit 项目中引入依赖：

```bash
moon add fixpointofbeing/agy-ahp
```

### 编写自定义 AHP Host（服务端）

引入 `fixpointofbeing/agy-ahp/ahp_host` 与 `fixpointofbeing/agy-ahp/ahp_ws`，约 15 行代码即可将你自己的 MoonBit Agent 暴露给 VS Code Agents 窗口：

```moonbit
async fn main {
  let host = @ahp_host.AhpHost::from_turn_handler(
    provider="my-agent",
    display_name="My MoonBit Agent",
    async fn(ctx, req) {
      ctx.emit_reasoning("正在思考用户请求...")
      ctx.emit_markdown("你好！收到你的问题：\{req.text}")
      ctx.emit_usage(input_tokens=12L, output_tokens=18L)
      ctx.complete()
    },
  )
  let server = @ahp_ws.AhpServer::bind(@ahp_ws.ServerConfig::default(), host)
  server.run()
}
```

`TurnContext` 还内置了交互式工具权限审批（`ctx.request_tool_approval(...)`）、免审批工具执行状态（`ctx.mark_tool_running(...)` / `ctx.complete_tool(...)`）、标题动态刷新（`ctx.set_title(...)`）及中途取消检测（`ctx.is_active()`）。

### 编写 AHP Client（客户端）

引入 `fixpointofbeing/agy-ahp/ahp`、`fixpointofbeing/agy-ahp/ahp_client` 与 `fixpointofbeing/agy-ahp/ahp_ws`（也可通过 `AhpClient::from_endpoint` 运行在内存通道或自定义帧流上）：

```moonbit
async fn run_client() -> Unit {
  let actions : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(kind=Unbounded)
  @ahp_ws.with_ws_client(
    "ws://127.0.0.1:18765/ahp",
    on_action=env => { let _ = actions.try_put(env) },
    async fn(client) {
      let _ = client.initialize()
      client.create_session("ahp-session:/demo-1")

      let sess = @ahp.SessionState::from_json(
        client.subscribe("ahp-session:/demo-1").state,
      )
      let chat_uri = sess.default_chat
      let mut chat = @ahp.ChatState::from_json(client.subscribe(chat_uri).state)

      let _ = client.start_turn(chat_uri, "turn-1", "Hello AHP!")
      for ;; {
        let env = actions.get()
        if env.channel == chat_uri {
          chat = @ahp.reduce_chat(chat, env.action)
          if chat.turns.length() == 1 {
            break
          }
        }
      }
    },
  )
}
```

## 可运行示例

完整示例说明见 [`examples/README.md`](examples/README.md)（前 3 个示例无需安装 `agy` 即可直接复现）：

```bash
# 1. 自包含的回环 WebSocket 客户端 + 自定义 AhpHost 流式端到端示例
moon run examples/client_demo

# 2. 自定义 MoonBit AHP Host 示例（监听 127.0.0.1:18766/ahp，含交互式工具审批）
moon run examples/custom_host

# 3. 使用独立伪 ACP 脚本验证完整 ACP v1 -> AHP 1.2.0 桥接链路
moon run cmd/main -- --acp-cmd python3 --acp-arg examples/fake_acp_agent.py

# 4. 一键启动桥接并拉起 VS Code Agents Window 连接指定工作区
#    （自动使用隔离 --user-data-dir、跳过 Copilot 首次登录弹窗并禁用本地 skills 扫描）
moon run examples/vscode_launch -- /path/to/workspace
```

更多截图：[`client_demo` 终端运行截图](docs/media/01-client-demo.png) · [`fake_acp_agent.py` VS Code 联调截图](docs/media/02-fake-acp-agent-vscode.png)。

### 内置零 Token 快捷命令

连接 ACP 桥接后，可直接在 VS Code Agents Window 聊天框输入：
- `/context`：查看当前模型、上下文窗口占用进度条（`used / size`）与本会话累计 input/output Token。
- `/quota`（别名 `/usage`）：调用 `agy usage --json` 以 Markdown 表格展示周额度（Weekly）与 5 小时额度（5-Hour）剩余比例及重置时间。

## 协议支持范围

- **已支持**：`ping`、`initialize`（SemVer 协商）、`reconnect`（快照恢复）、`subscribe`（遇到 `flowControl` 提议按规范优雅回退普通投递）、`unsubscribe`、`listSessions`、`createSession`、`disposeSession`、`fetchTurns`、`resolveSessionConfig`、`resourceResolve`、`resourceList`、`resourceRead`、`SessionModelInfo.maxContextWindow`、`dispatchAction`（`chat/turnStarted`、`chat/turnCancelled`、`chat/toolCallConfirmed`、`chat/draftChanged`、`chat/isReadChanged`、`chat/configChanged`、`session/configChanged`、`session/titleChanged`、`session/activeClientSet`、`session/isReadChanged`、`session/isArchivedChanged`、`root/configChanged`）。
- **暂不在本期范围（未实现接口按 JSON-RPC 规范返回明确错误）**：SQLite 持久化与断线重连 Replay Buffer、可写文件接口与文件监听、Git Changesets 面板、远程终端（Terminal）及窗口流控。

## 常见问题排查

- **在 VS Code Agents Window 首次发消息时一直转圈 30~90 秒才开始响应**：
  VS Code Agents Window 在向任意远程 Agent Host 发出 `createSession` 之前，会强制扫描 `$HOME` 下的 `~/.copilot/skills`、`~/.agents/skills`、`~/.claude/skills`（即使指定了独立的 `--user-data-dir` 也会扫描），并将所有启用 Skill 目录里的**每个子文件**逐个读取、算哈希并打包进 `vscode-synced-customization`。如果其中某个 Skill 目录包含数千个文件（例如大型本地文档/Wiki 类 Skill），VS Code 渲染进程会卡在打包阶段长达数十秒。
  **解决方法**：在 Agents Window 左侧 **Customizations → Skills** 中关闭对应巨型 Skill，或在 VS Code `settings.json` 中**同时**关闭 `chat.useAgentSkills` 并排除上述 3 个 `$HOME` 默认目录（实测仅设 `"chat.useAgentSkills": false` 仍无法阻止 Customizations 模块扫描默认路径；关闭后不影响 `agy acp` 自身加载原生技能）：
  ```json
  {
    "chat.useAgentSkills": false,
    "chat.agentSkillsLocations": {
      "~/.copilot/skills": false,
      "~/.agents/skills": false,
      "~/.claude/skills": false
    }
  }
  ```
  *（或直接运行 `moon run examples/vscode_launch -- /path/to/workspace`，会自动写入上述配置并附带 `--skip-sessions-welcome` 免登录弹窗启动。）*
- **开启 `--verbose` 抓包排查时**：
  请配合 `stdbuf -oL` 并将日志重定向到工作区之外（例如 `stdbuf -oL agy-ahp --verbose > /tmp/agy-ahp.log 2>&1`），避免 `stdout` 块缓冲导致日志文件为空，也避免持续写入工作区触发 VS Code 反复执行 `git status`。

## 开源协议

[MIT](LICENSE)
