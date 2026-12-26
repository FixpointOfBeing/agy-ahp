# agy-ahp

An [Agent Host Protocol (AHP)](https://microsoft.github.io/agent-host-protocol/) server / ACP-to-AHP adapter written in [MoonBit](https://www.moonbitlang.com/), enabling VS Code's **Agents Window** (and other AHP 1.x clients) to connect to **Google Antigravity** (`agy acp`) and any [Agent Client Protocol (ACP v1)](https://agentclientprotocol.com/) coding agent.

## Architecture

```
VS Code Agents Window / AHP Client
        │  AHP 1.2.0 (JSON-RPC 2.0 over WebSocket)
        ▼
    agy-ahp (MoonBit Native)
        │  ACP v1 (JSON-RPC 2.0 over stdio NDJSON)
        ▼
  agy acp (or any ACP v1 agent)
```

## Status

Work in progress — building the MoonBit AHP 1.2.0 protocol core, ACP v1 client, and WebSocket gateway.

## License

[MIT](LICENSE)
