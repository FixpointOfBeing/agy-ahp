# agy-ahp

English | [简体中文](README.zh-CN.md)

A lightweight [Agent Host Protocol (AHP 1.2.0)](https://microsoft.github.io/agent-host-protocol/) server and **ACP v1 → AHP 1.2.0** bridge written in [MoonBit](https://www.moonbitlang.com/) (Native target), enabling **VS Code Agents Window** (`code --agents`) and other AHP 1.x clients to connect to **Google Antigravity** (`agy acp`) or any [Agent Client Protocol (ACP v1)](https://agentclientprotocol.com/) coding agent.

## Features

- **Native Single Binary**: Built with MoonBit Native and `moonbitlang/async` (zero C FFI, no Node.js/Python runtime required at runtime).
- **AHP 1.2.0 Protocol Library (`ahp/`)**:
  - Strict SemVer protocol version negotiation (verified against all 24 official AHP test cases).
  - Pure, immutable reducers (`reduce_root`, `reduce_session`, `reduce_chat`) keeping real-time broadcast actions and snapshot queries 100% consistent.
- **Generic ACP v1 Client (`acp/`)**:
  - Speaks JSON-RPC 2.0 over stdio NDJSON (`initialize`, `authenticate`, `session/new`, `session/close`, `session/prompt`, `session/cancel`, `session/set_config_option`, `session/set_model`, `session/set_mode`).
  - Supports both modern `configOptions` and legacy `models` / `modes` responses.
  - Handles bidirectional server-to-client `session/request_permission` tool approval prompts.
- **Low-Latency Shared ACP Host (`bridge/`)**:
  - Background-prewarms a shared `agy acp` process on startup and multiplexes sessions across it (cutting `createSession` latency from ~6s cold start to ~100–200ms).
  - Streams Markdown deltas (`chat/delta`), thinking chunks (`chat/reasoning`), tool call lifecycles (`chat/toolCallStart` / `Ready` / `Confirmed` / `Complete`), token usage (`chat/usage`), and session title updates (`session/titleChanged`).
  - Exposes ACP models via `root/agentsChanged` and non-model options (such as `mode` and `thought_level`) via `resolveSessionConfig` & `session/configChanged`.
  - Read-only workspace resource APIs (`resourceResolve`, `resourceList`, `resourceRead` with UTF-8/Base64 encoding, MIME detection, and `vscode-agent-host://` URI unwrapping).
  - Built-in `--mock` streaming backend (`bridge/mock_backend.mbt`) for offline testing and demos.
- **HTTP & WebSocket Server (`server/`)**:
  - `GET /healthz` health endpoint and WebSocket `/ahp` endpoint with optional `Authorization: Bearer <token>` or `?token=<token>` authentication and millisecond-timestamped wire-tap logs.

## Architecture

```text
VS Code Agents Window (AHP 1.2.0 Client)
        │  JSON-RPC 2.0 over WebSocket (ws://127.0.0.1:8765/ahp)
        ▼
  agy-ahp (MoonBit Native)
    ├── rpc/        Transport-agnostic JSON-RPC 2.0 Endpoint (WebSocket / stdio Lines / Memory) & AHP error codes
    ├── ahp/        AHP 1.2.0 wire types, SemVer negotiation, UTC ISO-8601 formatter & pure reducers
    ├── acp/        Generic ACP v1 stdio NDJSON client with bidirectional permission requests
    ├── bridge/     AhpHost state engine, ACP bridge, read-only resource APIs & standalone Mock backend
    ├── server/     HTTP /healthz + WebSocket /ahp server with optional token auth & wire-tap hooks
    └── cmd/main/   CLI entry point (defaults to `agy acp`)
        │  JSON-RPC 2.0 over stdio NDJSON
        ▼
  agy acp (Google Antigravity / any ACP v1 coding agent)
```

## Prerequisites

- [MoonBit toolchain](https://www.moonbitlang.com/download/) (`moon` 0.1.x / MoonBit 1.0)
- [Google Antigravity CLI](https://antigravity.google/) (`agy` on `$PATH`, signed in) — or any ACP v1-compatible CLI agent (not required for `--mock` mode)
- VS Code with Agents Window (`code --agents`)

## Build & Test

```bash
# Type-check with warnings denied
moon check --deny-warn

# Run full test suite (54 tests across rpc, ahp, acp, bridge, and server,
# including a spawned simulated ACP v1 subprocess end-to-end WebSocket test)
moon test

# Build optimized native binary
moon build --release cmd/main
```

The compiled binary is written to `_build/native/release/build/cmd/main/main.exe`.

## Usage

### 1. Start the Bridge Server

Default mode (connects to `agy acp` on `127.0.0.1:8765/ahp`):

```bash
moon run cmd/main
# or run the compiled binary directly:
./_build/native/release/build/cmd/main/main.exe
```

Useful variants:

```bash
# Use a custom port and Bearer/query token
./_build/native/release/build/cmd/main/main.exe --port 8766 --token my-secret

# Run offline streaming Mock Host (no ACP subprocess spawned)
./_build/native/release/build/cmd/main/main.exe --mock --port 8766

# Connect to any other ACP v1 coding agent
./_build/native/release/build/cmd/main/main.exe \
  --acp-cmd my-acp-agent \
  --acp-arg --stdio \
  --provider my-agent \
  --name "My ACP Agent"

# Hide raw JSON-RPC wire-tap frames
./_build/native/release/build/cmd/main/main.exe --quiet
```

### CLI Options

| Flag | Default | Description |
|---|---|---|
| `--host <addr>` | `127.0.0.1` | TCP bind address |
| `--port <port>` | `8765` | TCP listen port (`0` selects an ephemeral port) |
| `--path <path>` | `/ahp` | WebSocket endpoint path |
| `--token <token>` | *(none)* | Optional auth token (`Authorization: Bearer <token>` or `?token=<token>`) |
| `--acp-cmd <cmd>` | `agy` | ACP v1 agent executable |
| `--acp-arg <arg>` | `acp` *(when `--acp-cmd` is default)* | Repeatable argument passed to the ACP executable |
| `--auth-method <id>` | *(first advertised)* | Explicit ACP `authenticate` `methodId` |
| `--provider <id>` | `antigravity` | AHP agent provider identifier |
| `--name <name>` | `Antigravity` | AHP agent display name shown in VS Code |
| `--mock` | `false` | Run built-in streaming Mock Host instead of spawning an ACP subprocess |
| `--quiet` | `false` | Suppress raw JSON-RPC wire-tap logs |
| `-h`, `--help` | — | Print usage information |

### 2. Connect from VS Code Agents Window

Add the remote agent host to your VS Code `settings.json`:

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

If you passed `--token my-secret`, include `"connectionToken": "my-secret"` in the entry above.

Then launch VS Code Agents Window (or use an isolated profile while testing alongside other AHP hosts):

```bash
code --agents
# or isolated profile:
code --agents --user-data-dir /tmp/vscode-agy-ahp
```

Verify server liveness at any time:

```bash
curl http://127.0.0.1:8765/healthz
# {"ok":true,"serverSeq":0}
```

## Protocol Scope

- **Supported**: `ping`, `initialize` (SemVer negotiation), `reconnect` (snapshot recovery), `subscribe` (with graceful fallback to ordinary delivery on `flowControl` offers), `unsubscribe`, `listSessions`, `createSession`, `disposeSession`, `fetchTurns`, `resolveSessionConfig`, `resourceResolve`, `resourceList`, `resourceRead`, `dispatchAction` (`chat/turnStarted`, `chat/turnCancelled`, `chat/toolCallConfirmed`, `chat/draftChanged`, `chat/isReadChanged`, `session/configChanged`, `session/titleChanged`, `session/activeClientSet`, `session/isReadChanged`, `session/isArchivedChanged`, `root/configChanged`).
- **Out of scope (returns standard JSON-RPC errors where applicable)**: persistent SQLite session storage & replay buffer, writable filesystem APIs (`resourceWrite`/`Copy`/`Mkdir`) & file watchers, Git changesets, remote terminals, and windowed flow control.

## License

[MIT](LICENSE)
