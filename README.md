# agy-ahp — Google Antigravity & ACP-to-AHP Bridge + MoonBit AHP SDK

[![CI](https://github.com/FixpointOfBeing/agy-ahp/actions/workflows/ci.yml/badge.svg)](https://github.com/FixpointOfBeing/agy-ahp/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

English | [简体中文](README.zh-CN.md)

**`agy-ahp`** is a lightweight, native **ACP-to-AHP bridge** and reusable **[Agent Host Protocol](https://microsoft.github.io/agent-host-protocol/) 1.2.0 SDK** written in [MoonBit](https://www.moonbitlang.com/). It lets **VS Code Agents Window** connect directly to **Google Antigravity** or any other [Agent Client Protocol](https://agentclientprotocol.com/) v1 coding agent:

1. **Ready-to-run `agy-ahp` Bridge Server**: Compiles to a single native executable with zero Node.js or Python runtime dependencies. It translates stdio **ACP v1** into WebSocket **AHP 1.2.0** with streaming chat, reasoning, tool approvals, model and mode switching, and read-only workspace browsing.
2. **Reusable MoonBit AHP 1.2.0 SDK**: Clean modular design providing zero-I/O protocol types and state reducers, transport-agnostic async Client and Host SDKs, and a WebSocket adapter so MoonBit projects can easily build custom AHP clients or agent hosts.

## Why `agy-ahp`?

- **Use Google Antigravity inside VS Code Agents Window**: `agy acp` speaks stdio ACP, while VS Code's multi-session Agents Window speaks WebSocket AHP. `agy-ahp` bridges the two protocols with ~115ms prewarmed session startup.
- **Universal ACP → AHP Bridge**: Works out of the box with `agy acp` and can wrap any other ACP v1 CLI coding agent via `--acp-cmd` and `--acp-arg`.
- **First MoonBit SDK for Agent Host Protocol**: Provides both client and server building blocks alongside official TypeScript, Go, Kotlin, Swift, Rust, and .NET AHP libraries.

## Feature Matrix

| Category | Capabilities |
| :--- | :--- |
| **AHP 1.2.0 Core Protocol & SDK** | Pure MoonBit, zero-I/O protocol library in `ahp/` covering SemVer `initialize` negotiation, JSON-RPC 2.0 encoding/decoding, and pure state reducers for the `root`, `session`, and `chat` channels. Paired with modular `ahp_client`, `ahp_host`, and `ahp_ws` packages so MoonBit developers can build custom Agent Hosts, protocol test doubles, or bridge tools. |
| **Generic ACP v1 Client & Native Bridge** | Compiles to a single native executable with no Node.js or Python runtime required. Drives stdio line-delimited JSON-RPC for `agy acp` out of the box or any other ACP v1 CLI coding agent such as `pi-acp` via `--acp-cmd`, handling tool permission requests from the upstream agent. Authenticates before binding the port and reuses a prewarmed shared process for ~115ms new-session startup. |
| **Native WebSocket Server & Multi-Client Sync** | Built on `moonbitlang/async` exposing `/ahp` and `/healthz`. Supports creating, listing, subscribing, reconnecting, and disposing sessions. Multiple VS Code windows or AHP clients can subscribe to the same session simultaneously and stay synchronized in real time via monotonically ordered `serverSeq` broadcasts and reducer state snapshots. |
| **Streaming Chat, Tools & Model Controls** | Real-time streaming Markdown replies, reasoning thoughts, tool call status updates, and token usage reporting. Forwards tool execution confirmations to VS Code for interactive `Allow` / `Deny` approval. Supports switching across all Antigravity models, changing Thinking Level and Mode mid-conversation, VS Code's native `1M` context window meter, and zero-token `/context` and `/quota` commands. |
| **Protocol Scope: Supported** | `ping`, `initialize` version negotiation, `reconnect` snapshot recovery, `subscribe` / `unsubscribe` with graceful fallback when clients request flow control, `listSessions`, `createSession`, `disposeSession`, `fetchTurns`, `resolveSessionConfig`, read-only workspace browsing via `resourceResolve` / `resourceList` / `resourceRead`, and `dispatchAction` for `chat/turnStarted`, `chat/turnCancelled`, `chat/toolCallConfirmed`, `chat/draftChanged`, `chat/isReadChanged`, `chat/isArchivedChanged`, `chat/truncated`, `chat/configChanged`, `session/configChanged`, `session/titleChanged`, `session/activeClientSet`, `session/activeClientRemoved`, `session/isReadChanged`, `session/isArchivedChanged`, and `root/configChanged`. |
| **Protocol Scope: Out of Scope** | Unimplemented methods return standard JSON-RPC `MethodNotFound` or `InvalidParams` errors: SQLite persistence and replay buffer, writable filesystem APIs and file watchers, Git changesets, remote terminals, multimodal attachments, `/` completions, multi-chat branching, and windowed flow control. |
| **Local Security & Reliability** | Listens on localhost `127.0.0.1:18765` by default. Enforces mandatory token authentication by auto-generating a random token on startup and appending it to the URL. Strictly limits file browsing to allowed workspace folders and blocks symbolic links pointing outside them. Rejects unauthorized browser origins, hides raw prompt and tool traffic unless `--verbose` is set, isolates per-connection errors, and guards broadcasts and approvals with timeouts. |
| **Tests, Cross-Platform CI & Examples** | 74 pure MoonBit unit tests and offline WebSocket end-to-end tests, verified by Linux, macOS, and Windows GitHub Actions CI. Includes ready-to-run examples `client_demo`, `custom_host`, `vscode_launch`, and `multi_client_demo`, plus direct bridging to `pi-acp`. |

## Demos

### 1. Real MoonBit Bugfix + Interactive Tool Approval

Antigravity reads the workspace, pops up VS Code's native `Allow` / `Deny` tool confirmation card before running `moon test`, fixes the off-by-one bug in `lib.mbt`, and verifies all tests pass — with VS Code's native **`1M`** context window meter enabled.

![Real MoonBit bugfix and tool approval demo](docs/media/05-real-bugfix-demo.gif)

[Full HD MP4](docs/media/05-real-bugfix-demo.mp4) · [Tool Approval Screenshot](docs/media/05-real-bugfix-approval.png) · [Fix Verified Screenshot](docs/media/05-real-bugfix-done.png)

### 2. Multi-Client Real-Time State Sync & Cross-Window Tool Approval

Launch two side-by-side VS Code Agents Windows connected to the same `agy-ahp` bridge via `moon run examples/multi_client_demo -- /path/to/workspace`. Send Turn 1 in the left window and the session immediately appears in the right window's sidebar with synchronized title updates, streaming thoughts, and tool confirmation cards; click **`Allow`** in the right window to unblock both windows in lockstep, then send Turn 2 from the right window and approve its tool call from the left window.

![Multi-client real-time state sync and cross-window tool approval demo](docs/media/08-multi-client-sync-demo.gif)

[Full HD MP4](docs/media/08-multi-client-sync-demo.mp4)

### 3. Built-in Zero-Token `/context` & `/quota` Commands

Type `/context` to inspect live context window usage and cumulative token counts, or type `/quota` or `/usage` to check Google Antigravity's Weekly and 5-Hour remaining limits without spending any model tokens.

![Built-in /context and /quota commands demo](docs/media/06-config-context-quota-demo.gif)

[Full HD MP4](docs/media/06-config-context-quota-demo.mp4) · [`/context` Screenshot](docs/media/06-slash-context.png) · [`/quota` Screenshot](docs/media/06-slash-quota.png)

### 4. Google Antigravity Model Directory & Workspace Chat

Browse and switch across all Antigravity models directly inside VS Code Agents Window.

![Google Antigravity model picker and workspace chat demo](docs/media/04-agy-acp-demo.gif)

[Full HD MP4](docs/media/04-agy-acp-demo.mp4) · [Model Picker Screenshot](docs/media/04-agy-acp-models.png) · [Chat Screenshot](docs/media/04-agy-acp-chat.png)

### 5. Bridging Third-Party ACP Agents: `pi-acp` Tool Calls

Connect `pi-acp` to VS Code Agents Window via `moon run examples/vscode_launch -- --acp-cmd pi-acp --provider pi --name "Pi"`. Pi runs `read` tool calls on `config.json` and `src/calc.mbt`, displays full tool inputs and outputs in VS Code, and summarizes the project version and exported MoonBit functions.

![pi-acp tool call demo in VS Code Agents Window](docs/media/07-pi-acp-tool-call-demo.gif)

[Full HD MP4](docs/media/07-pi-acp-tool-call-demo.mp4)

### 6. Custom MoonBit AHP Host + Interactive Tool Approval

Build a standalone custom agent in ~50 lines of MoonBit using `@ahp_host.AhpHost` and connect it directly to VS Code Agents Window — see `examples/custom_host`.

![Custom MoonBit AHP Host interactive tool approval demo](docs/media/03-custom-host-tool-approval.gif)

[Full HD MP4](docs/media/03-custom-host-tool-approval.mp4) · [Approval Card Screenshot](docs/media/03-custom-host-tool-approval.png) · [Approved Result Screenshot](docs/media/03-custom-host-approved.png)

## Architecture & Package Layout

```text
VS Code Agents Window / AHP Client
        │  JSON-RPC 2.0 over WebSocket (ws://127.0.0.1:18765/ahp?token=...)
        ▼
  agy-ahp (MoonBit)
    ├── ahp/          Zero-I/O AHP 1.2.0 wire types, error codes, SemVer negotiation & pure reducers
    ├── ahp_client/   Transport-agnostic async AHP Client SDK
    ├── ahp_host/     Transport-agnostic async AHP Host SDK with TurnContext, broadcast & resource APIs
    ├── ahp_ws/       WebSocket adapter: client dialer + AhpServer with /healthz & /ahp endpoints
    ├── rpc/          Socket-free JSON-RPC 2.0 Endpoint over memory, stdio lines, or custom frames
    ├── acp/          Generic ACP v1 stdio NDJSON client with tool permission requests
    ├── bridge/       ACP v1 -> AhpHost adapter with prewarmed shared ACP process & multi-session multiplexing
    └── cmd/main/     CLI executable entry point, defaulting to `agy acp` on 127.0.0.1:18765
        │  JSON-RPC 2.0 over stdio NDJSON
        ▼
  agy acp (Google Antigravity / any ACP v1 coding agent)
```

## Installation

Prerequisites:
- [MoonBit toolchain](https://www.moonbitlang.com/download/) with `moonc >= 1.0.0-rc3`.
- [Google Antigravity CLI](https://antigravity.google/) signed in with `agy` on `$PATH`, or any ACP v1 CLI agent such as `pi-acp`. Not needed for `--mock` or `examples/custom_host`.

Add the SDK library to an existing MoonBit module:

```bash
moon add fixpointofbeing/agy-ahp
```

Or build the standalone native bridge binary from source:

```bash
git clone https://github.com/FixpointOfBeing/agy-ahp.git
cd agy-ahp
moon build --release cmd/main
```

## Running `agy-ahp` with VS Code Agents Window

### 1. Start the Bridge Server

By default, `agy-ahp` authenticates `agy acp`, binds to **`127.0.0.1:18765/ahp`**, generates a fresh random access token, and prints the ready-to-use URL `ws://127.0.0.1:18765/ahp?token=<token>`:

```bash
agy-ahp
```

Common options:

```bash
# Custom listen port
agy-ahp --port 18766

# Built-in offline streaming Mock Host without spawning an external agent
agy-ahp --mock

# Bridge any other ACP v1 coding agent
agy-ahp --acp-cmd my-acp-agent --acp-arg --stdio --provider my-agent --name "My ACP Agent"

# Allow read-only browsing of additional workspace directories
agy-ahp --allow-dir ~/Workspace/project-a --allow-dir ~/Workspace/project-b

# Enable raw JSON-RPC frame logs for protocol debugging
agy-ahp --verbose

# Disable lifecycle logs as well
agy-ahp --quiet
```

| Flag | Default | Description |
|---|---|---|
| `--host <addr>` | `127.0.0.1` | TCP bind address |
| `--port <port>` | `18765` | TCP listen port; pass `0` to pick any free port automatically |
| `--path <path>` | `/ahp` | WebSocket endpoint path |
| `--allow-dir <path>` | Current working dir | Workspace root allowed for read-only file browsing; can be passed multiple times |
| `--allow-origin <url>` | `vscode-file://vscode-app` | Extra WebSocket `Origin` allowed to connect; can be passed multiple times |
| `--acp-cmd <cmd>` | `agy` | ACP v1 agent executable to launch |
| `--acp-arg <arg>` | `acp` for default `agy` | Argument passed to the ACP executable; can be passed multiple times |
| `--auth-method <id>` | First advertised method | Explicit ACP authentication method ID when an upstream agent advertises multiple methods |
| `--provider <id>` | `antigravity` | AHP agent provider identifier |
| `--name <name>` | `Antigravity` | Agent display name shown in VS Code |
| `--mock` | `false` | Run built-in offline streaming Mock Host instead of spawning an ACP subprocess |
| `--verbose` | `false` | Print raw JSON-RPC frames to stdout for protocol debugging; off by default |
| `--quiet` | `false` | Disable connection and session lifecycle logs |
| `-h`, `--help` | — | Print usage information |

### Security Model

- **Mandatory token authentication**: Every WebSocket connection must present a valid token, or it is rejected with `401 Unauthorized`. A fresh 192-bit URL-safe random token is generated on every startup and appended to the printed URL; tokens are never passed via CLI flags so they cannot leak into process lists or shell history. The server accepts `Authorization: Bearer <token>`, `?token=<token>`, and VS Code's `?tkn=<token>`.
- **Localhost-only by default**: Binds only to `127.0.0.1:18765` unless `--host` is explicitly changed.
- **Strict workspace confinement**: File-browsing APIs resolve symbolic links to their real physical path before checking that the target stays inside the `--allow-dir` roots, rejecting anything outside with `PermissionDenied`. Connected clients cannot expand allowed directories on their own.
- **Browser origin protection**: WebSocket handshakes carrying an `Origin` header outside the allowlist are rejected with `403 Forbidden` and logged, stopping arbitrary web pages in your browser from connecting to the local bridge while allowing VS Code Agents Window and native CLI clients out of the box.
- **No accidental prompt logging**: Raw JSON-RPC frame logging is disabled by default so prompts and tool outputs are not printed to the terminal unless you pass `--verbose`.

### 2. Configure VS Code

Copy the tokenized address printed by `agy-ahp`, such as `127.0.0.1:18765/ahp?token=<printed-token>`, into your VS Code `settings.json` — or run **Agents: Add Remote Agent Host...** in VS Code and paste the printed `ws://...` URL directly.

We also recommend disabling VS Code's local skills scan by setting both `chat.useAgentSkills` and the default `$HOME` entries in `chat.agentSkillsLocations` to `false`. This prevents large skill folders under `$HOME` from slowing down initial session startup, while `agy acp` still loads its own native skills independently:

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

### Writing a Custom AHP Host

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
  println("Listening on \{server.ws_url()}")
  server.run()
}
```

`TurnContext` also supports interactive tool permission dialogs via `ctx.request_tool_approval`, auto-running tool status updates via `ctx.mark_tool_running` and `ctx.complete_tool`, dynamic session title updates via `ctx.set_title`, and cancellation checks via `ctx.is_active`.

### Writing an AHP Client

Import `fixpointofbeing/agy-ahp/ahp`, `fixpointofbeing/agy-ahp/ahp_client`, and `fixpointofbeing/agy-ahp/ahp_ws` to connect over WebSocket, or use `AhpClient::from_endpoint` over any custom frame transport:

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

## Runnable Examples

See [`examples/README.md`](examples/README.md) for standalone reproducible demos (`custom_host` works completely offline without `agy`):

```bash
# 1. Real ACP-to-AHP client demo over loopback WebSocket (pass a custom prompt or use the built-in default)
moon run examples/client_demo -- "Explain AHP in 3 bullet points"

# 2. Custom MoonBit AHP Host on 127.0.0.1:18766/ahp with interactive tool approval
moon run examples/custom_host

# 3. Bridge another ACP v1 CLI agent such as pi-acp into VS Code Agents Window
moon run cmd/main -- --acp-cmd pi-acp --provider pi --name "Pi"

# 4. One-command launcher: starts agy-ahp and opens VS Code Agents Window on a workspace
#    Automatically uses an isolated profile, skips the welcome modal, and disables local skills scan
moon run examples/vscode_launch -- /path/to/workspace

# 5. Interactive multi-client sync demo: opens 2 VS Code Agents Windows + a live MoonBit WebSocket observer
moon run examples/multi_client_demo -- /path/to/workspace
```

Additional screenshot: [`client_demo` Terminal](docs/media/01-client-demo.png).

## License

[MIT](LICENSE). Protocol specification and bridge design informed by [microsoft/agent-host-protocol](https://github.com/microsoft/agent-host-protocol) (MIT) and [formulahendry/ahp-acp-gateway](https://github.com/formulahendry/ahp-acp-gateway) (MIT); clean-room native MoonBit implementation, not a code port.
