# agy-ahp — Google Antigravity 与 ACP-to-AHP 协议桥接器 + MoonBit AHP SDK

[![CI](https://github.com/FixpointOfBeing/agy-ahp/actions/workflows/ci.yml/badge.svg)](https://github.com/FixpointOfBeing/agy-ahp/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[English](README.md) | 简体中文

**`agy-ahp`** 是一个基于 [MoonBit](https://www.moonbitlang.com/) 实现的原生轻量级 **ACP-to-AHP 协议桥接器**与可复用 **[Agent Host Protocol](https://microsoft.github.io/agent-host-protocol/) 1.2.0 SDK**，让 **VS Code Agents 窗口**可以直接连接 **Google Antigravity** 或任意兼容 [Agent Client Protocol](https://agentclientprotocol.com/) v1 的 AI 编程助手：

1. **开箱即用的 `agy-ahp` 桥接服务**：编译为单文件原生可执行程序，运行时零 Node.js 或 Python 依赖，将 stdio **ACP v1** 实时桥接为 WebSocket **AHP 1.2.0**，完整支持流式对话、思考过程、工具权限审批、模型与工作模式切换及只读工作区浏览。
2. **可复用的 MoonBit AHP 1.2.0 SDK**：采用清晰的分层模块化设计，包含零 I/O 协议类型与状态管理、传输无关的异步 Client 与 Host SDK 及 WebSocket 传输层，方便其他 MoonBit 项目快速开发自定义 AHP 客户端或 Agent 服务端。

## 为什么使用 `agy-ahp`？

- **在 VS Code Agents 窗口中直连 Google Antigravity**：`agy acp` 采用命令行 stdio ACP 协议，而 VS Code 多会话 Agents 窗口采用 WebSocket AHP 协议；`agy-ahp` 负责在两者之间实时转换，并通过后台常驻进程预热将新建会话延迟压至 ~115ms。
- **通用 ACP → AHP 桥接器**：默认适配 `agy acp`，也可通过 `--acp-cmd` 与 `--acp-arg` 无缝桥接任意其他兼容 ACP v1 的 CLI 编程助手。
- **MoonBit 生态首个 AHP 协议 SDK**：补齐官方 TypeScript / Go / Kotlin / Swift / Rust / .NET 之外的 MoonBit 客户端与服务端开发套件。

## 实机演示

### 1. 真实 MoonBit 代码排障 + 交互式工具审批

Antigravity 读取工作区源码后，在运行 `moon test` 前弹出 VS Code 原生 `Allow` / `Deny` 工具权限审批卡片，定位并修复 `lib.mbt` 的越界 Bug 后跑通全部单测，并点亮右下角 VS Code 原生 **`1M`** 上下文窗口指示器。

![真实 MoonBit 代码排障与工具审批演示](docs/media/05-real-bugfix-demo.gif)

[高清 MP4](docs/media/05-real-bugfix-demo.mp4) · [工具审批截图](docs/media/05-real-bugfix-approval.png) · [修复验收截图](docs/media/05-real-bugfix-done.png)

### 2. 内置零 Token 命令 `/context` 与 `/quota`

在对话中直接输入 `/context` 查看当前上下文窗口占用与累计 Token，或输入 `/quota` / `/usage` 查询 Google Antigravity 的周额度与 5 小时剩余额度，全程不消耗模型 Token。

![内置 /context 与 /quota 命令演示](docs/media/06-config-context-quota-demo.gif)

[高清 MP4](docs/media/06-config-context-quota-demo.mp4) · [`/context` 截图](docs/media/06-slash-context.png) · [`/quota` 截图](docs/media/06-slash-quota.png)

### 3. Google Antigravity 8 模型切换与工作区对话

在 VS Code Agents 窗口中直接浏览并切换全部 8 个 Antigravity 真实模型。

![Google Antigravity 模型列表与工作区对话演示](docs/media/04-agy-acp-demo.gif)

[高清 MP4](docs/media/04-agy-acp-demo.mp4) · [模型选择器截图](docs/media/04-agy-acp-models.png) · [工作区对话截图](docs/media/04-agy-acp-chat.png)

### 4. 自定义 MoonBit AHP Host + 交互式工具审批

基于 `@ahp_host.AhpHost` 用约 50 行 MoonBit 代码编写独立 Agent Host，直连 VS Code Agents 窗口触发交互式审批，源码见 `examples/custom_host`。

![自定义 MoonBit AHP Host 交互式工具审批演示](docs/media/03-custom-host-tool-approval.gif)

[高清 MP4](docs/media/03-custom-host-tool-approval.mp4) · [审批弹窗截图](docs/media/03-custom-host-tool-approval.png) · [审批完成截图](docs/media/03-custom-host-approved.png)

## 功能矩阵

| 分类 | 核心能力 |
| :--- | :--- |
| **ACP → AHP 桥接器** | 编译为原生单文件可执行程序，运行时零 Node.js 或 Python 依赖；通过 WebSocket AHP 1.2.0 将 **VS Code Agents 窗口**直连到 **Google Antigravity** 或任意 ACP v1 命令行 Agent；启动前先完成认证检查并常驻预热共享进程，新建会话延迟仅约 115ms。 |
| **交互式对话与控制** | 实时流式输出回复与思考过程；弹出 VS Code 原生 `Allow` / `Deny` 工具权限审批卡片；支持在 8 个 Antigravity 真实模型间切换并点亮右下角原生 `1M` 上下文窗口指示器；支持在对话中途随时切换思考深度与工作模式；内置不消耗模型 Token 的 `/context` 命令用于查看上下文占用与累计 Token，以及 `/quota` 或 `/usage` 命令用于查看周额度与 5 小时剩余额度。 |
| **MoonBit AHP 1.2.0 SDK** | 包含 `ahp`、`ahp_client`、`ahp_host`、`ahp_ws` 4 个模块化子包，方便在 MoonBit 中快速开发自定义 AHP 客户端或 Agent 服务端：提供零 I/O 协议类型与状态管理、传输无关的异步 Client 与 Host 接口、位于 `rpc/` 的独立 JSON-RPC 2.0 消息层，以及开箱即用的 WebSocket 客户端与服务端。 |
| **协议范围：已支持** | 支持 `ping`、`initialize` 版本协商、`reconnect` 断线快照恢复、`subscribe` 与 `unsubscribe` 订阅并在客户端请求流控时自动优雅回退普通投递、`listSessions`、`createSession`、`disposeSession`、`fetchTurns`、`resolveSessionConfig`、只读工作区浏览 `resourceResolve` / `resourceList` / `resourceRead`，以及 `dispatchAction` 涵盖的 `chat/turnStarted`、`chat/turnCancelled`、`chat/toolCallConfirmed`、`chat/draftChanged`、`chat/isReadChanged`、`chat/configChanged`、`session/configChanged`、`session/titleChanged`、`session/activeClientSet`、`session/isReadChanged`、`session/isArchivedChanged` 与 `root/configChanged`。 |
| **协议范围：暂不在本期** | 未实现能力按 JSON-RPC 规范返回明确错误：SQLite 持久化存储与消息重放缓冲、文件写入与文件变更监听、Git 变更面板、远程终端及窗口流控。 |
| **本地安全与稳定性** | 默认仅允许本机 `127.0.0.1:18765` 访问；强制令牌鉴权，每次启动自动生成随机令牌并拼入连接 URL；严格将文件浏览限制在允许的工作区目录内并阻止通过符号链接越界读取外部文件；通过来源白名单阻止本机其他浏览器网页私连驱动 Agent，默认仅放行 VS Code 与本地原生客户端；默认不在终端打印对话与工具原文，仅在开启 `--verbose` 时记录；单个连接异常互不影响，并对广播与审批设置超时保护。 |
| **跨平台与可运行示例** | 原生支持 Linux、macOS 与 Windows，经三平台自动 CI 验证；附带可直接运行的示例：`client_demo` 演示完整客户端交互、`custom_host` 演示带工具审批的自定义 Agent、`vscode_launch` 一键拉起 VS Code Agents 窗口，并支持直接桥接 `pi-acp` 等第三方 ACP Agent。 |

## 架构与子包划分

```text
VS Code Agents Window / AHP Client
        │  JSON-RPC 2.0 over WebSocket (ws://127.0.0.1:18765/ahp?token=...)
        ▼
  agy-ahp (MoonBit)
    ├── ahp/          零 I/O 纯协议层：AHP 1.2.0 双向强类型、错误码、SemVer 协商与纯 Reducers
    ├── ahp_client/   传输无关的异步 AHP 客户端 SDK
    ├── ahp_host/     传输无关的异步 AHP 服务端 Host SDK，提供 TurnContext、多端广播与只读资源 API
    ├── ahp_ws/       WebSocket 传输适配层：客户端拨号 + AhpServer 服务端 /healthz 与 /ahp
    ├── rpc/          无网络依赖的 JSON-RPC 2.0 Endpoint，支持内存通道、stdio 按行流或自定义帧
    ├── acp/          通用 ACP v1 stdio NDJSON 客户端，支持工具权限审批请求
    ├── bridge/       ACP v1 -> AhpHost 适配器，负责后台预热共享 ACP 进程与多会话复用
    └── cmd/main/     CLI 可执行入口，默认在 127.0.0.1:18765 对接 `agy acp`
        │  JSON-RPC 2.0 over stdio NDJSON
        ▼
  agy acp (Google Antigravity / 任意 ACP v1 编程 Agent)
```

## 安装与构建

前置环境：
- [MoonBit 工具链](https://www.moonbitlang.com/download/)，要求 `moonc >= 1.0.0-rc3`。
- 已登录并加入 `$PATH` 的 [Google Antigravity CLI](https://antigravity.google/) `agy`，或任意兼容 ACP v1 的 CLI Agent 如 `pi-acp`；运行 `--mock` 或 `examples/client_demo` 时不需要。

在已有 MoonBit 项目中引入 SDK 依赖：

```bash
moon add fixpointofbeing/agy-ahp
```

或从源码编译原生单文件桥接服务：

```bash
git clone https://github.com/FixpointOfBeing/agy-ahp.git
cd agy-ahp
moon build --release cmd/main
```

## 连接 VS Code Agents Window

### 1. 启动服务

默认情况下，`agy-ahp` 会先完成 `agy acp` 认证，再绑定 **`127.0.0.1:18765/ahp`**、自动生成随机访问令牌，并打印已拼好令牌的完整连接 URL `ws://127.0.0.1:18765/ahp?token=<token>`：

```bash
agy-ahp
```

常用启动选项：

```bash
# 自定义监听端口
agy-ahp --port 18766

# 运行内置离线流式 Mock Host，不启动外部子进程
agy-ahp --mock

# 对接其他任意 ACP v1 编程 Agent
agy-ahp --acp-cmd my-acp-agent --acp-arg --stdio --provider my-agent --name "My ACP Agent"

# 允许只读浏览额外的工作区目录
agy-ahp --allow-dir ~/Workspace/project-a --allow-dir ~/Workspace/project-b

# 调试协议时显式开启原始 JSON-RPC 帧抓包日志
agy-ahp --verbose

# 同时关闭连接生命周期日志
agy-ahp --quiet
```

| 参数 | 默认值 | 说明 |
|---|---|---|
| `--host <addr>` | `127.0.0.1` | TCP 监听地址 |
| `--port <port>` | `18765` | TCP 监听端口，传 `0` 自动分配空闲端口 |
| `--path <path>` | `/ahp` | WebSocket 路径 |
| `--allow-dir <path>` | 启动时的当前目录 | 允许只读浏览的工作区根目录，可重复多次传入 |
| `--allow-origin <url>` | `vscode-file://vscode-app` | 额外允许连接的 WebSocket `Origin` 来源白名单，可重复多次传入 |
| `--acp-cmd <cmd>` | `agy` | 要启动的外部 ACP v1 可执行命令 |
| `--acp-arg <arg>` | 默认命令时为 `acp` | 传递给 ACP 命令的参数，可重复多次传入 |
| `--auth-method <id>` | 首个声明方式 | 当上游 ACP Agent 提供多种认证方式时，显式指定要使用的认证方式 ID |
| `--provider <id>` | `antigravity` | AHP Agent Provider 标识 |
| `--name <name>` | `Antigravity` | 在 VS Code 中显示的 Agent 名称 |
| `--mock` | `false` | 使用内置离线流式 Mock Host，不拉起外部 ACP 进程 |
| `--verbose` | `false` | 将原始 JSON-RPC 报文打印到标准输出便于排查协议，默认关闭 |
| `--quiet` | `false` | 同时关闭连接与会话生命周期日志 |
| `-h`, `--help` | — | 显示帮助信息 |

### 本地安全边界说明

- **强制令牌鉴权**：所有 WebSocket 连接都必须携带有效令牌，未带或错误令牌一律返回 `401 Unauthorized`。每次启动会自动生成 192 位安全随机令牌并拼入打印的 URL，不支持命令行传参，避免令牌经由进程参数列表或 Shell 历史泄露；服务端同时兼容 `Authorization: Bearer <token>`、`?token=<token>` 与 VS Code 的 `?tkn=<token>`。
- **默认仅允许本机访问**：默认绑定 `127.0.0.1:18765`，除非显式传入 `--host`。
- **严格限制工作区文件浏览范围**：文件浏览接口会先将符号链接解析为真实物理路径，再校验是否位于 `--allow-dir` 允许的根目录内，越界或符号链接逃逸一律拒绝，且客户端无法自行扩大允许读取的目录范围。
- **防止浏览器网页跨站劫持**：凡携带 `Origin` 请求头且不在白名单中的握手请求均返回 `403 Forbidden` 并记录拒绝日志，阻止本机任意浏览器网页私连驱动 Agent，同时默认放行 VS Code Agents 窗口与无 `Origin` 的本地原生客户端。
- **默认关闭原文抓包**：默认仅输出连接与会话生命周期日志，不会把 Prompt、工具参数或输出打印到终端，仅在显式传入 `--verbose` 时记录。

### 2. 配置 VS Code

将 `agy-ahp` 启动后打印的带令牌地址 `127.0.0.1:18765/ahp?token=<printed-token>` 填入 VS Code 的 `settings.json`，或者在命令面板执行 **Agents: Add Remote Agent Host...** 直接粘贴打印的 `ws://...` URL。

建议同时将 `chat.useAgentSkills` 以及 `chat.agentSkillsLocations` 中的默认 `$HOME` 技能目录设为 `false`，避免大体积本地技能目录拖慢首次建会话；这不影响 `agy acp` 自身独立加载原生技能：

```json
{
  "chat.remoteAgentHosts": [
    {
      "address": "127.0.0.1:18765/ahp?token=<printed-token>",
      "name": "Antigravity (agy-ahp)"
    }
  ],
  "chat.useAgentSkills": false,
  "chat.agentSkillsLocations": {
    "~/.copilot/skills": false,
    "~/.agents/skills": false,
    "~/.claude/skills": false
  }
}
```

启动 VS Code Agents 窗口：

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

### 编写自定义 AHP Host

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
  println("Listening on \{server.ws_url()}")
  server.run()
}
```

`TurnContext` 还内置了交互式工具权限审批 `ctx.request_tool_approval`、免审批工具状态更新 `ctx.mark_tool_running` 与 `ctx.complete_tool`、标题动态刷新 `ctx.set_title` 及中途取消检测 `ctx.is_active`。

### 编写 AHP Client

引入 `fixpointofbeing/agy-ahp/ahp`、`fixpointofbeing/agy-ahp/ahp_client` 与 `fixpointofbeing/agy-ahp/ahp_ws` 通过 WebSocket 连接服务端，也可通过 `AhpClient::from_endpoint` 运行在内存通道或自定义帧流上：

```moonbit
async fn run_client() -> Unit {
  let actions : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(kind=Unbounded)
  @ahp_ws.with_ws_client(
    "ws://127.0.0.1:18765/ahp?token=<printed-token>",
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

完整示例说明见 [`examples/README.md`](examples/README.md)，前 2 个示例完全离线、无需安装 `agy` 即可直接复现：

```bash
# 1. 自包含的回环 WebSocket 客户端 + 自定义 AhpHost 流式端到端示例
moon run examples/client_demo

# 2. 自定义 MoonBit AHP Host 示例，监听 127.0.0.1:18766/ahp 并演示交互式工具审批
moon run examples/custom_host

# 3. 桥接第三方 ACP v1 Agent 如 pi-acp 接入 VS Code Agents 窗口
moon run cmd/main -- --acp-cmd pi-acp --provider pi --name "Pi"

# 4. 一键启动桥接并拉起 VS Code Agents 窗口连接指定工作区
#    自动使用隔离配置目录、跳过首次欢迎弹窗并禁用本地 skills 扫描
moon run examples/vscode_launch -- /path/to/workspace
```

更多截图：[`client_demo` 终端运行截图](docs/media/01-client-demo.png)。

## 开源协议

[MIT](LICENSE)
