# `agy-ahp` 可运行示例

[English](README.md) | 简体中文

本目录包含覆盖 **MoonBit AHP 1.2.0 SDK** 与 **ACP-to-AHP 桥接服务**的最小可复现示例。

## 1. 真实端到端 ACP-to-AHP 客户端示例（`examples/client_demo`）

在回环地址上启动真实的 ACP 桥接服务（默认对接 `agy acp`，也可用 `--acp-cmd` 切换其他 ACP v1 Agent）与 `@ahp_ws.AhpServer`，通过 `@ahp_ws.with_ws_client` 建立 WebSocket 连接、创建会话、发送自定义提示词（不传则使用内置的 AHP vs ACP 默认提示词），实时流式打印思考过程与 Markdown 回复（如遇工具调用确认自动放行），最后输出 Token 用量：

```bash
# 使用内置默认提示词
moon run examples/client_demo

# 传入自定义提示词
moon run examples/client_demo -- "用 3 点总结这个仓库"

# 对接其他 ACP v1 Agent（例如 pi-acp）
moon run examples/client_demo -- --acp-cmd pi-acp --provider pi "你好 Pi"
```

## 2. 面向 VS Code 的自定义 MoonBit AHP Host（`examples/custom_host`）

启动一个监听在 `127.0.0.1:18766/ahp` 的独立自定义 MoonBit Agent，支持流式思考过程、交互式工具权限审批（`ctx.request_tool_approval`）与 Markdown 回复：

```bash
moon run examples/custom_host
```

将终端打印出的带令牌地址（`127.0.0.1:18766/ahp?token=<printed-token>`）添加到 VS Code 的 `chat.remoteAgentHosts`（或将打印出的 `ws://...` URL 粘贴到 **Agents: Add Remote Agent Host...**），然后运行 `code --agents` 即可直接对话。

## 3. 桥接其他 ACP v1 Agent（`pi-acp`）

`agy-ahp` 并不局限于 `agy acp`——你可以通过 `--acp-cmd` 将 `pi-acp` 等任意兼容 ACP v1 的命令行 Agent 直接桥接到 VS Code Agents 窗口：

```bash
moon run cmd/main -- --acp-cmd pi-acp --provider pi --name "Pi"
```

## 4. 一键启动 VS Code Agents 窗口（`examples/vscode_launch`）

在进程内启动 `agy-ahp`，自动创建隔离的 VS Code `--user-data-dir` 配置目录，预写 `chat.remoteAgentHosts` 并关闭 `"chat.useAgentSkills": false`（避免 VS Code 首次建会话时打包 `$HOME` 下大型本地 skills 目录导致卡顿 30–90 秒），随后携带 `--skip-sessions-welcome`（跳过首次 Copilot 登录弹窗）在目标工作区直接打开 **VS Code Agents 窗口**：

```bash
# 连接真实 Google Antigravity（`agy acp`）并在目标工作区打开 VS Code Agents 窗口
moon run examples/vscode_launch -- /path/to/workspace

# 离线 Mock Host 模式（无需安装 `agy`）
moon run examples/vscode_launch -- --mock /path/to/workspace

# 直接将 pi-acp 桥接到 VS Code Agents 窗口
moon run examples/vscode_launch -- --acp-cmd pi-acp --provider pi --name "Pi" /path/to/workspace
```

常用参数：`--user-data-dir <dir>` 复用持久化隔离配置目录，`--windows 2` 同时打开多个隔离窗口连接同一服务，`--enable-skills` 重新启用 VS Code skills 打包，`--no-launch` 仅生成 `settings.json` 并打印启动命令而不自动拉起 VS Code。

## 5. 交互式多客户端状态同步演示（`examples/multi_client_demo`）

启动 `agy-ahp`（默认对接 `agy acp`），同时拉起 **两个**隔离的 VS Code Agents 窗口连接同一服务，并在当前终端挂载一个原生 MoonBit `@ahp_client` WebSocket 同步观察者，方便左右并排实操验证多端实时同步（新会话出现、流式增量输出、跨窗口工具审批及接力追问）：

```bash
# 真实 Google Antigravity（`agy acp`）+ 2 个 VS Code 窗口 + 终端 MoonBit 实时观察者
moon run examples/multi_client_demo -- /path/to/workspace

# 离线 Mock Host 模式（无需安装 `agy`）
moon run examples/multi_client_demo -- --mock /path/to/workspace
```

## 6. 内置离线 Mock 模式（`--mock`）

启动完整的 **AHP 1.2.0 WebSocket 服务端**（`127.0.0.1:18765/ahp` 与 `/healthz`，包含令牌鉴权、会话管理、多端状态同步与只读工作区浏览），但后端挂载进程内模拟 Agent（`AhpHost::new_mock`），无需拉起 `agy acp` 子进程，也不调用任何外部大模型接口：

- 暴露模拟 Agent（`Antigravity (Mock)`）与占位模型（`mock-default`，128K 上下文窗口）。
- 收到用户消息后，按每片 `40ms` 的节奏流式回显包含原消息内容的模拟 Markdown 回复，完整走通真实 AHP 对话生命周期（`chat/responsePart` → `chat/delta` → `chat/turnComplete`），并支持中途取消（`chat/turnCancelled`）。
- 适合在未安装或未登录 `agy` 的离线环境下，快速验证 VS Code Agents 窗口连通性、多客户端状态同步或调试自定义 AHP 客户端（`examples/vscode_launch -- --mock` 与 `examples/multi_client_demo -- --mock` 同样支持该模式）。

```bash
moon run cmd/main -- --mock
```
