# agy-ahp

[English](README.md) | 简体中文

基于 [MoonBit](https://www.moonbitlang.com/)（Native 原生目标）编写的轻量级 [Agent Host Protocol (AHP 1.2.0)](https://microsoft.github.io/agent-host-protocol/) 服务端与 **ACP v1 → AHP 1.2.0** 协议桥接器，让 **VS Code Agents Window**（`code --agents`）及其他 AHP 1.x 客户端可以直接连接 **Google Antigravity**（`agy acp`）或任意兼容 [Agent Client Protocol (ACP v1)](https://agentclientprotocol.com/) 的 AI 编程助手。

## 核心特性

- **原生单文件二进制**：基于 MoonBit Native 与 `moonbitlang/async` 实现（零 C FFI，运行时无需 Node.js / Python 环境）。
- **AHP 1.2.0 协议库（`ahp/`）**：
  - 严格 SemVer 协议版本协商（通过官方全部 24 条版本协商测试用例）。
  - 纯函数不可变 Reducer 状态机（`reduce_root` / `reduce_session` / `reduce_chat`），保证实时广播事件流与随时重新 `subscribe` 拉取的快照 100% 一致。
- **通用 ACP v1 客户端（`acp/`）**：
  - 支持基于 stdio NDJSON 的 JSON-RPC 2.0 通信（`initialize`、`authenticate`、`session/new`、`session/close`、`session/prompt`、`session/cancel`、`session/set_config_option`、`session/set_model`、`session/set_mode`）。
  - 同时兼容现代 `configOptions` 与旧式 `models` / `modes` 字段。
  - 支持双向服务端反向请求 `session/request_permission` 工具权限审批。
- **低延迟共享 ACP 宿主（`bridge/`）**：
  - 服务启动后后台预热共享 `agy acp` 常驻进程并支持多会话复用（将 `createSession` 冷启动耗时从 ~6s 降至 ~100–200ms）。
  - 完整流式映射 Markdown 回复（`chat/delta`）、思考过程（`chat/reasoning`）、工具调用全生命周期（`chat/toolCallStart` / `Ready` / `Confirmed` / `Complete`）、Token 用量（`chat/usage`）与会话标题更新（`session/titleChanged`）。
  - 自动通过 `root/agentsChanged` 同步模型列表，并通过 `resolveSessionConfig` 与 `session/configChanged` 透出及双向同步非模型配置项（如 `mode` 工作模式、`thought_level` 思考强度）。
  - 提供只读工作区资源接口（`resourceResolve`、`resourceList`、`resourceRead`，支持 UTF-8 / Base64 编码、MIME 识别、UTF-8 多字节百分号路径解码及 `vscode-agent-host://` URI 解包）。
  - 内置独立的 `--mock` 流式模拟后端（`bridge/mock_backend.mbt`），便于离线调试与演示。
- **HTTP 与 WebSocket 服务（`server/`）**：
  - 提供 `GET /healthz` 健康检查与 `/ahp` WebSocket 端点，支持可选的 `Authorization: Bearer <token>` 或 `?token=<token>` 鉴权以及毫秒级时间戳抓包日志。

## 架构总览

```text
VS Code Agents Window (AHP 1.2.0 Client)
        │  JSON-RPC 2.0 over WebSocket (ws://127.0.0.1:8765/ahp)
        ▼
  agy-ahp (MoonBit Native)
    ├── rpc/        传输无关的 JSON-RPC 2.0 Endpoint（WebSocket / stdio Lines / Memory）与 AHP 错误码
    ├── ahp/        AHP 1.2.0 线协议类型、SemVer 协商、UTC ISO-8601 格式化与纯 Reducer 状态机
    ├── acp/        通用 ACP v1 stdio NDJSON 客户端（含双向工具权限审批）
    ├── bridge/     AhpHost 状态宿主、ACP 桥接、只读工作区资源接口与独立 Mock 后端
    ├── server/     HTTP /healthz + WebSocket /ahp 服务（含可选鉴权与抓包日志回调）
    └── cmd/main/   CLI 入口（默认对接 `agy acp`）
        │  JSON-RPC 2.0 over stdio NDJSON
        ▼
  agy acp (Google Antigravity / 任意 ACP v1 编程 Agent)
```

## 环境准备

- [MoonBit 工具链](https://www.moonbitlang.com/download/)（`moon` 0.1.x / MoonBit 1.0）
- [Google Antigravity CLI](https://antigravity.google/)（`$PATH` 中存在已登录的 `agy`），或任意兼容 ACP v1 的 CLI Agent（使用 `--mock` 模式时不需要）
- 支持 Agents Window 的 VS Code（`code --agents`）

## 编译与测试

```bash
# 零警告静态检查
moon check --deny-warn

# 运行全部 54 个测试（覆盖 rpc / ahp / acp / bridge / server，
# 包含拉起真实模拟 ACP v1 子进程的 WebSocket 端到端测试）
moon test

# 构建 Native Release 单文件可执行程序
moon build --release cmd/main
```

构建产物位于 `_build/native/release/build/cmd/main/main.exe`。

## 使用方法

### 1. 启动桥接服务

默认模式（自动对接 `agy acp`，监听 `127.0.0.1:8765/ahp`）：

```bash
moon run cmd/main
# 或直接运行编译产物：
./_build/native/release/build/cmd/main/main.exe
```

常用启动示例：

```bash
# 自定义端口并开启 Bearer / ?token= 鉴权
./_build/native/release/build/cmd/main/main.exe --port 8766 --token my-secret

# 运行内置离线流式 Mock 模式（不启动外部 ACP 子进程）
./_build/native/release/build/cmd/main/main.exe --mock --port 8766

# 对接其他任意 ACP v1 编程 Agent
./_build/native/release/build/cmd/main/main.exe \
  --acp-cmd my-acp-agent \
  --acp-arg --stdio \
  --provider my-agent \
  --name "My ACP Agent"

# 关闭原始 JSON-RPC 帧抓包日志
./_build/native/release/build/cmd/main/main.exe --quiet
```

### CLI 参数一览

| 参数 | 默认值 | 说明 |
|---|---|---|
| `--host <addr>` | `127.0.0.1` | TCP 监听地址 |
| `--port <port>` | `8765` | TCP 监听端口（传 `0` 自动分配空闲端口） |
| `--path <path>` | `/ahp` | WebSocket 路径 |
| `--token <token>` | *（无）* | 可选访问令牌（支持 `Authorization: Bearer <token>` 或 `?token=<token>`） |
| `--acp-cmd <cmd>` | `agy` | 外部 ACP v1 可执行命令 |
| `--acp-arg <arg>` | `acp` *（仅默认命令时）* | 传递给 ACP 命令的参数（可重复多次） |
| `--auth-method <id>` | *（首个声明方式）* | 显式指定 ACP `authenticate` 的 `methodId` |
| `--provider <id>` | `antigravity` | AHP Agent Provider 标识 |
| `--name <name>` | `Antigravity` | 在 VS Code 中显示的 Agent 名称 |
| `--mock` | `false` | 使用内置流式 Mock Host，不拉起外部 ACP 进程 |
| `--quiet` | `false` | 关闭原始 JSON-RPC 帧抓包日志 |
| `-h`, `--help` | — | 显示帮助信息 |

### 2. 在 VS Code Agents Window 中连接

在 VS Code 的 `settings.json` 中添加远程 Agent Host：

```json
{
  "chat.remoteAgentHosts": [
    {
      "address": "127.0.0.1:8765/ahp",
      "name": "Antigravity (agy-ahp)"
    }
  ]
}
```

如果启动时指定了 `--token my-secret`，在上述配置项中补充 `"connectionToken": "my-secret"` 即可。

然后启动 VS Code Agents Window（如需与其他 AHP 会话隔离测试，可指定独立 `--user-data-dir`）：

```bash
code --agents
# 或使用独立配置目录启动：
code --agents --user-data-dir /tmp/vscode-agy-ahp
```

可随时通过 `/healthz` 检查服务存活状态：

```bash
curl http://127.0.0.1:8765/healthz
# {"ok":true,"serverSeq":0}
```

## 协议支持范围

- **已支持**：`ping`、`initialize`（SemVer 协商）、`reconnect`（快照恢复）、`subscribe`（遇到 `flowControl` 提议按规范优雅回退普通投递）、`unsubscribe`、`listSessions`、`createSession`、`disposeSession`、`fetchTurns`、`resolveSessionConfig`、`resourceResolve`、`resourceList`、`resourceRead`、`dispatchAction`（`chat/turnStarted`、`chat/turnCancelled`、`chat/toolCallConfirmed`、`chat/draftChanged`、`chat/isReadChanged`、`session/configChanged`、`session/titleChanged`、`session/activeClientSet`、`session/isReadChanged`、`session/isArchivedChanged`、`root/configChanged`）。
- **暂不在本期范围（未实现接口按 JSON-RPC 规范返回明确错误）**：SQLite 持久化与断线重连 Replay Buffer、可写文件接口（`resourceWrite`/`Copy`/`Mkdir`）与文件监听、Git Changesets 面板、远程终端（Terminal）及窗口流控。

## 开源协议

[MIT](LICENSE)
