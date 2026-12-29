# agy-ahp — Google Antigravity & ACP-to-AHP Bridge / Adapter (+ MoonBit AHP SDK)

[![CI](https://github.com/FixpointOfBeing/agy-ahp/actions/workflows/ci.yml/badge.svg)](https://github.com/FixpointOfBeing/agy-ahp/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

English | [简体中文](README.zh-CN.md)

**`agy-ahp`** is a lightweight, native **ACP-to-AHP bridge / adapter (adaptor) and gateway** plus a reusable **[Agent Host Protocol (AHP 1.2.0)](https://microsoft.github.io/agent-host-protocol/) SDK** written in [MoonBit](https://www.moonbitlang.com/). It lets **VS Code Agents Window** (`code --agents`, via `chat.remoteAgentHosts`) connect directly to **Google Antigravity** (`agy acp`) or any [Agent Client Protocol (ACP v1)](https://agentclientprotocol.com/) coding agent:

1. **Ready-to-run `agy-ahp` Bridge / Adapter Server**: Native single-file executable (zero Node.js / Python runtime required) translating stdio **ACP v1** (`agy acp`) into WebSocket **AHP 1.2.0** with streaming chat, reasoning, tool approvals, model & mode switching, and read-only workspace browsing.
2. **Reusable MoonBit AHP 1.2.0 SDK (`ahp` · `ahp_client` · `ahp_host` · `ahp_ws`)**: Transport-agnostic wire types, pure reducers, async Client SDK, async Host SDK (`TurnContext`), and WebSocket adapter — modeled after the official Rust (`ahp-types` · `ahp` · `ahp-ws`) SDK so third-party MoonBit projects can easily build custom AHP clients or agent hosts.

## Why `agy-ahp`?

- **Use Google Antigravity (`agy`) inside VS Code Agents Window**: `agy acp` speaks stdio ACP, while VS Code's multi-session Agents Window speaks WebSocket AHP. `agy-ahp` bridges the two protocols with ~115ms prewarmed session startup.
- **Universal ACP → AHP Adapter / Bridge**: Works out of the box with `agy acp` and can wrap any other ACP v1 CLI coding agent via `--acp-cmd` / `--acp-arg`.
- **First MoonBit SDK for Agent Host Protocol**: Provides both client and server (`AhpHost`) building blocks alongside official Rust, TypeScript, Go, Kotlin, Swift, and .NET AHP libraries.

## Demos

### 1. Real MoonBit Bugfix + Interactive Tool Approval (`agy acp` via `examples/vscode_launch`)

Antigravity reads the workspace, pops up VS Code's native tool confirmation card (`Allow` / `Deny`) before running `moon test`, fixes the off-by-one bug in `lib.mbt`, and verifies all tests pass — with VS Code's native **`1M`** context window meter enabled via `SessionModelInfo.maxContextWindow`.

![Real MoonBit bugfix and tool approval demo](docs/media/05-real-bugfix-demo.gif)

[Full HD MP4](docs/media/05-real-bugfix-demo.mp4) · [Tool Approval Screenshot](docs/media/05-real-bugfix-approval.png) · [Fix Verified Screenshot](docs/media/05-real-bugfix-done.png)

### 2. Built-in Zero-Token `/context` & `/quota` Commands

Type `/context` to inspect the live conversation context window usage (`used / size` + cumulative tokens) or `/quota` (alias `/usage`) to query Google Antigravity's Weekly & 5-Hour remaining limits via `agy usage --json` without spending any LLM tokens.

![Built-in /context and /quota commands demo](docs/media/06-config-context-quota-demo.gif)

[Full HD MP4](docs/media/06-config-context-quota-demo.mp4) · [`/context` Screenshot](docs/media/06-slash-context.png) · [`/quota` Screenshot](docs/media/06-slash-quota.png)

### 3. Google Antigravity Model Directory (8 Real Models) & Workspace Chat

![Google Antigravity model picker and workspace chat demo](docs/media/04-agy-acp-demo.gif)

[Full HD MP4](docs/media/04-agy-acp-demo.mp4) · [Model Picker Screenshot](docs/media/04-agy-acp-models.png) · [Chat Screenshot](docs/media/04-agy-acp-chat.png)

### 4. Custom MoonBit AHP Host + Interactive Tool Approval (`examples/custom_host`)

Build a standalone custom agent in ~50 lines of MoonBit using `@ahp_host.AhpHost` and connect it directly to VS Code Agents Window.

![Custom MoonBit AHP Host interactive tool approval demo](docs/media/03-custom-host-tool-approval.gif)

[Full HD MP4](docs/media/03-custom-host-tool-approval.mp4) · [Approval Card Screenshot](docs/media/03-custom-host-tool-approval.png) · [Approved Result Screenshot](docs/media/03-custom-host-approved.png)

## Architecture & Package Layout

```text
VS Code Agents Window / AHP Client
        │  JSON-RPC 2.0 over WebSocket (ws://127.0.0.1:18765/ahp)
        ▼
  agy-ahp (MoonBit)
    ├── ahp/          Zero-I/O AHP 1.2.0 wire types (to_json + from_json), error codes, SemVer & pure reducers
    ├── ahp_client/   Transport-agnostic async AHP Client SDK
    ├── ahp_host/     Transport-agnostic async AHP Host SDK (custom Agent TurnContext, broadcast & resource APIs)
    ├── ahp_ws/       WebSocket transport adapter (with_ws_client dialer + AhpServer HTTP /healthz & WS /ahp)
    ├── rpc/          Socket-free JSON-RPC 2.0 Endpoint over @peer.Frames (memory / stdio lines / custom frames)
    ├── acp/          Generic ACP v1 stdio NDJSON client with bidirectional permission requests
    ├── bridge/       ACP v1 -> AhpHost adapter (prewarmed shared ACP process & multi-session multiplexing)
    └── cmd/main/     CLI executable entry point (defaults to `agy acp` on 127.0.0.1:18765)
        │  JSON-RPC 2.0 over stdio NDJSON
        ▼
  agy acp (Google Antigravity / any ACP v1 coding agent)
```

## Quick Install (`~/.local/bin/agy-ahp`)

Prerequisites:
- [MoonBit toolchain](https://www.moonbitlang.com/download/) (`moonc >= 1.0.0-rc3`)
- [Google Antigravity CLI](https://antigravity.google/) (`agy` on `$PATH`, signed in) — or any ACP v1 CLI agent (not needed for `--mock` or `examples/client_demo`)
- `python3` / `python` *(optional, only required when running the simulated ACP subprocess E2E test in `moon test` or `examples/fake_acp_agent.py`; not needed at runtime)*

Build and install to `~/.local/bin/agy-ahp` in one step:

```bash
./install.sh
```

Or check, test, and build manually:

```bash
moon check --deny-warn
moon test
moon build --release cmd/main
```

## Running `agy-ahp` with VS Code Agents Window

### 1. Start the Bridge Server

Default mode listens on **`127.0.0.1:18765/ahp`** and prewarms `agy acp` in the background:

```bash
agy-ahp
```

Common options:

```bash
# Custom port and Bearer / ?token= authentication
agy-ahp --port 18766 --token my-secret

# Built-in offline streaming Mock Host (no external subprocess spawned)
agy-ahp --mock

# Bridge any other ACP v1 coding agent
agy-ahp --acp-cmd my-acp-agent --acp-arg --stdio --provider my-agent --name "My ACP Agent"

# Allow browsing an additional workspace directory (repeatable; defaults to cwd)
agy-ahp --allow-dir ~/Workspace/project-a --allow-dir ~/Workspace/project-b

# Enable raw JSON-RPC wire-tap logs for protocol debugging (off by default)
agy-ahp --verbose

# Disable lifecycle logs as well
agy-ahp --quiet
```

| Flag | Default | Description |
|---|---|---|
| `--host <addr>` | `127.0.0.1` | TCP bind address |
| `--port <port>` | `18765` | TCP listen port (`0` selects an ephemeral port) |
| `--path <path>` | `/ahp` | WebSocket endpoint path |
| `--token <token>` | *(none)* | Optional auth token (`Authorization: Bearer <token>`, `?token=<token>`, or VS Code `?tkn=<token>`, constant-time check) |
| `--allow-dir <path>` | *(current working dir)* | Repeatable workspace root allowed for `resource*` APIs (symlink-safe `realpath` check) |
| `--allow-origin <url>` | `vscode-file://vscode-app` | Repeatable extra WebSocket `Origin` allowlist (VS Code Agents Window's Electron origin and originless native clients are allowed by default) |
| `--acp-cmd <cmd>` | `agy` | ACP v1 agent executable |
| `--acp-arg <arg>` | `acp` *(when `--acp-cmd` is default)* | Repeatable argument passed to the ACP executable |
| `--auth-method <id>` | *(first advertised)* | Explicit ACP `authenticate` `methodId` |
| `--provider <id>` | `antigravity` | AHP agent provider identifier |
| `--name <name>` | `Antigravity` | AHP agent display name shown in VS Code |
| `--mock` | `false` | Run built-in streaming Mock Host instead of spawning an ACP subprocess |
| `--verbose` | `false` | Enable raw JSON-RPC wire-tap frame logs (off by default to avoid logging prompts/tool data) |
| `--quiet` | `false` | Disable lifecycle logs as well |
| `-h`, `--help` | — | Print usage information |

### Security Model (Local Trust Boundary)

- **Loopback-only by default**: Listens on `127.0.0.1:18765`. If binding to a non-loopback address or sharing the host, always set `--token` and prefer `Authorization: Bearer <token>` over `?token=` (query strings may appear in proxy logs).
- **Workspace confinement**: `resourceResolve`, `resourceList`, and `resourceRead` resolve symlinks via `realpath` and reject any path outside the configured `--allow-dir` roots (default: the server's startup working directory) with `-32009 PermissionDenied`. Untrusted clients cannot expand allowed roots via `createSession.workingDirectories`.
- **Cross-Site WebSocket Hijacking (CSWSH) defense**: Any WebSocket handshake carrying an `Origin` header outside the allowlist is rejected with `403 Forbidden` (and logged), blocking arbitrary browser tabs (`http://` / `https://` / `null`) from driving the local bridge while allowing VS Code Agents Window (`vscode-file://vscode-app`) and originless native/CLI clients out of the box.
- **No accidental prompt/secret logging**: Raw JSON-RPC frame wire-tapping is disabled by default; pass `--verbose` only when actively debugging wire traffic.

### 2. Configure VS Code

Add the remote agent host to your VS Code `settings.json` (include `"connectionToken": "my-secret"` if `--token` was set):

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

Launch VS Code Agents Window:

```bash
code --agents
# or with an isolated profile:
code --agents --user-data-dir /tmp/vscode-agy-ahp
```

Health check:

```bash
curl http://127.0.0.1:18765/healthz
# {"ok":true,"serverSeq":0}
```

---

## MoonBit AHP SDK Quickstart

Add the module to your MoonBit project:

```bash
moon add fixpointofbeing/agy-ahp
```

### Writing a Custom AHP Host (Server)

Import `fixpointofbeing/agy-ahp/ahp_host` and `fixpointofbeing/agy-ahp/ahp_ws` to expose your own MoonBit agent to VS Code Agents Window in ~15 lines:

```moonbit
async fn main {
  let host = @ahp_host.AhpHost::from_turn_handler(
    provider="my-agent",
    display_name="My MoonBit Agent",
    async fn(ctx, req) {
      ctx.emit_reasoning("Thinking about the user's request...")
      ctx.emit_markdown("Hello! You asked: \{req.text}")
      ctx.emit_usage(input_tokens=12L, output_tokens=18L)
      ctx.complete()
    },
  )
  let server = @ahp_ws.AhpServer::bind(@ahp_ws.ServerConfig::default(), host)
  server.run()
}
```

`TurnContext` also supports interactive tool permission dialogs (`ctx.request_tool_approval(...)`), auto-running tools (`ctx.mark_tool_running(...)` / `ctx.complete_tool(...)`), dynamic title updates (`ctx.set_title(...)`), and cancellation checks (`ctx.is_active()`).

### Writing an AHP Client

Import `fixpointofbeing/agy-ahp/ahp`, `fixpointofbeing/agy-ahp/ahp_client`, and `fixpointofbeing/agy-ahp/ahp_ws` (or use `AhpClient::from_endpoint` over any custom `@peer.Frames` transport):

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

## Runnable Examples

See [`examples/README.md`](examples/README.md) for standalone reproducible demos (no `agy` installation required for demos 1–3):

```bash
# 1. Self-contained WebSocket Client + custom AhpHost end-to-end streaming demo
moon run examples/client_demo

# 2. Custom MoonBit AHP Host on 127.0.0.1:18766/ahp (with interactive tool approval)
moon run examples/custom_host

# 3. Full ACP v1 -> AHP 1.2.0 bridge backed by a minimal standalone Python ACP script
moon run cmd/main -- --acp-cmd python3 --acp-arg examples/fake_acp_agent.py

# 4. One-command launcher: starts agy-ahp + opens VS Code Agents Window on a workspace
#    (uses an isolated --user-data-dir, skips Copilot welcome modal, disables $HOME skills scan)
moon run examples/vscode_launch -- /path/to/workspace
```

Additional screenshots: [`client_demo` Terminal](docs/media/01-client-demo.png) · [`fake_acp_agent.py` in VS Code](docs/media/02-fake-acp-agent-vscode.png).

### Built-in Bridge Slash Commands (Zero LLM Tokens)

When connected to the ACP bridge in VS Code Agents Window, you can also send:
- `/context` — Displays current model, context window progress bar (`used / size`), and cumulative input/output tokens.
- `/quota` (or `/usage`) — Queries `agy usage --json` and renders a Markdown table of Weekly and 5-Hour remaining limits with reset times.

## Protocol Scope

- **Supported**: `ping`, `initialize` (SemVer negotiation), `reconnect` (snapshot recovery), `subscribe` (with graceful fallback to ordinary delivery on `flowControl` offers), `unsubscribe`, `listSessions`, `createSession`, `disposeSession`, `fetchTurns`, `resolveSessionConfig`, `resourceResolve`, `resourceList`, `resourceRead`, `SessionModelInfo.maxContextWindow`, `dispatchAction` (`chat/turnStarted`, `chat/turnCancelled`, `chat/toolCallConfirmed`, `chat/draftChanged`, `chat/isReadChanged`, `chat/configChanged`, `session/configChanged`, `session/titleChanged`, `session/activeClientSet`, `session/isReadChanged`, `session/isArchivedChanged`, `root/configChanged`).
- **Out of scope (returns standard JSON-RPC errors where applicable)**: persistent SQLite session storage & replay buffer, writable filesystem APIs & file watchers, Git changesets, remote terminals, and windowed flow control.

## Troubleshooting

- **First message in VS Code Agents Window spins for 30–90s before starting**:
  Before sending `createSession` to any Remote Agent Host, VS Code Agents Window scans `~/.copilot/skills`, `~/.agents/skills`, and `~/.claude/skills` (even when using a separate `--user-data-dir`) and bundles all enabled skill files into a virtual `vscode-synced-customization` package. If one of those skill folders contains thousands of files (for example, a large local wiki/docs skill), the VS Code renderer will stall while hashing and copying every file.
  **Fix**: Disable the heavy skill in Agents Window (**Customizations → Skills**), or disable both `chat.useAgentSkills` and the `$HOME` entries in `chat.agentSkillsLocations` in `settings.json` (setting `chat.useAgentSkills: false` alone does not stop the Customizations scanner from walking default skill directories; `agy acp` still loads its own native skills independently):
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
  *(Or launch via `moon run examples/vscode_launch -- /path/to/workspace`, which writes these settings automatically and passes `--skip-sessions-welcome`.)*
- **Slow initial connect in huge build directories**:
  When `--verbose` is enabled, redirect logs outside the workspace (e.g., `stdbuf -oL agy-ahp --verbose > /tmp/agy-ahp.log 2>&1`) so continuous log writes do not trigger repeated Git refreshes in VS Code.

## License

[MIT](LICENSE)
