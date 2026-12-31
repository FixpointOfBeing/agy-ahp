# `agy-ahp` Runnable Examples

This directory contains minimal, reproducible examples covering both the **MoonBit AHP 1.2.0 SDK** and the **ACP-to-AHP Bridge**.

## 1. End-to-End AHP Client & Embedded Host (`examples/client_demo`)

Spins up an ephemeral loopback `@ahp_ws.AhpServer` backed by a custom `@ahp_host.AhpHost`, connects over WebSocket using `@ahp_ws.with_ws_client`, creates a session, streams a full turn (reasoning + markdown + usage), and prints the reduced final state:

```bash
moon run examples/client_demo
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

Pass `--user-data-dir <dir>` to reuse a persistent isolated profile, `--enable-skills` to re-enable VS Code skill bundling, or `--no-launch` to print the generated `settings.json` and launch command without spawning VS Code.

## 5. Built-in Offline Mock Mode (`--mock`)

No external process required:

```bash
moon run cmd/main -- --mock
```
