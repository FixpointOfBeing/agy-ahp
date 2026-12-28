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

Add `"address": "127.0.0.1:18766/ahp"` to VS Code `chat.remoteAgentHosts` and launch `code --agents` to chat with it directly.

## 3. Standalone Simulated ACP v1 Agent (`examples/fake_acp_agent.py`)

If you do not have `agy` (Google Antigravity CLI) installed, you can test the full stdio **ACP v1 → WebSocket AHP 1.2.0** bridge with this zero-dependency Python 3 script:

```bash
moon run cmd/main -- --acp-cmd python3 --acp-arg examples/fake_acp_agent.py --provider demo-acp --name "Demo ACP Agent"
```

## 4. Built-in Offline Mock Mode (`--mock`)

No external process or Python required:

```bash
moon run cmd/main -- --mock
```
