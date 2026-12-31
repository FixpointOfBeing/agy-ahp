# `agy-ahp` Runnable Examples

English | [简体中文](README.zh-CN.md)

This directory contains minimal, reproducible examples covering both the **MoonBit AHP 1.2.0 SDK** and the **ACP-to-AHP Bridge**.

## 1. End-to-End Real ACP-to-AHP Client (`examples/client_demo`)

Starts a real ACP bridge (`agy acp` by default, or another ACP v1 agent via `--acp-cmd`) behind a loopback `@ahp_ws.AhpServer`, connects over WebSocket using `@ahp_ws.with_ws_client`, creates a session, sends your prompt (or a built-in default prompt about AHP vs ACP), streams reasoning and Markdown live to stdout, auto-approves tool calls if requested, and prints token usage:

```bash
# Use the built-in default prompt
moon run examples/client_demo

# Pass a custom prompt
moon run examples/client_demo -- "Summarize this repository in 3 bullet points"

# Use another ACP v1 agent such as pi-acp
moon run examples/client_demo -- --acp-cmd pi-acp --provider pi "Hello Pi"
```

## 2. Custom MoonBit AHP Host for VS Code (`examples/custom_host`)

Starts a standalone custom MoonBit Agent listening on `127.0.0.1:18766/ahp` with streaming reasoning, interactive tool approval (`ctx.request_tool_approval`), and Markdown output:

```bash
moon run examples/custom_host
```

Add the printed tokenized address (`127.0.0.1:18766/ahp?token=<printed-token>`) to VS Code `chat.remoteAgentHosts` (or paste the printed `ws://...` URL into **Agents: Add Remote Agent Host...**) and launch `code --agents` to chat with it directly.

## 3. Bridge Another ACP v1 Agent (`pi-acp`)

`agy-ahp` is not limited to `agy acp` — you can bridge any ACP v1 CLI agent such as `pi-acp` directly into VS Code Agents Window:

```bash
moon run cmd/main -- --acp-cmd pi-acp --provider pi --name "Pi"
```

## 4. One-Command VS Code Agents Window Launcher (`examples/vscode_launch`)

Starts `agy-ahp` in-process, creates an isolated VS Code `--user-data-dir` profile with `chat.remoteAgentHosts` preconfigured and `"chat.useAgentSkills": false` (preventing the 30–90s first-session stall caused by VS Code bundling large local skill directories under `$HOME`), and opens **VS Code Agents Window** with `--skip-sessions-welcome` (bypassing the first-run Copilot sign-in modal) directly on a target workspace:

```bash
# Real Google Antigravity (`agy acp`) + VS Code Agents Window on a workspace
moon run examples/vscode_launch -- /path/to/workspace

# Offline Mock Host (no `agy` required)
moon run examples/vscode_launch -- --mock /path/to/workspace

# Bridge pi-acp directly into VS Code Agents Window
moon run examples/vscode_launch -- --acp-cmd pi-acp --provider pi --name "Pi" /path/to/workspace
```

Pass `--user-data-dir <dir>` to reuse a persistent isolated profile, `--windows 2` to open multiple isolated VS Code windows against the same server, `--enable-skills` to re-enable VS Code skill bundling, or `--no-launch` to print the generated `settings.json` and launch command without spawning VS Code.

## 5. Interactive Multi-Client State Sync Demo (`examples/multi_client_demo`)

Starts `agy-ahp` (default `agy acp`), launches **two** isolated VS Code Agents Windows against the same server, and attaches a live MoonBit `@ahp_client` WebSocket observer in the terminal so you can operate side-by-side and verify real-time multi-client synchronization (session materialization, streaming deltas, cross-window tool approval, and follow-up turns):

```bash
# Real Google Antigravity (`agy acp`) + 2 VS Code Windows + live MoonBit terminal observer
moon run examples/multi_client_demo -- /path/to/workspace

# Offline Mock Host (no `agy` required)
moon run examples/multi_client_demo -- --mock /path/to/workspace
```

## 6. Built-in Offline Mock Mode (`--mock`)

Starts the full **AHP 1.2.0 WebSocket server** (`127.0.0.1:18765/ahp` and `/healthz`, including token auth, session management, multi-client sync, and read-only workspace browsing) backed by an in-process simulated agent (`AhpHost::new_mock`) instead of spawning `agy acp` or calling any external LLM:

- Advertises a simulated agent (`Antigravity (Mock)`) and model (`mock-default`, 128K context window).
- Echoes each incoming prompt back as a chunked streaming Markdown reply (`40ms` per chunk) exercising the real AHP turn lifecycle (`chat/responsePart` → `chat/delta` → `chat/turnComplete`), and supports mid-turn cancellation (`chat/turnCancelled`).
- Useful for verifying VS Code Agents Window connectivity, testing multi-client synchronization, or developing AHP clients completely offline without installing or signing into `agy` (also supported via `examples/vscode_launch -- --mock` and `examples/multi_client_demo -- --mock`).

```bash
moon run cmd/main -- --mock
```
