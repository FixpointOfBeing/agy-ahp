#!/usr/bin/env python3
"""Minimal standalone ACP v1 stdio agent for testing the agy-ahp bridge without `agy`.

Usage:
  moon run cmd/main -- --acp-cmd python3 --acp-arg examples/fake_acp_agent.py
"""

import json
import sys


def send(obj: dict) -> None:
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def main() -> None:
    next_session = 1
    for raw in sys.stdin:
        line = raw.strip()
        if not line:
            continue
        msg = json.loads(line)
        req_id = msg.get("id")
        method = msg.get("method", "")
        params = msg.get("params") or {}

        if method == "initialize":
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": 1,
                    "agentInfo": {"name": "fake-acp-agent", "version": "0.1.0"},
                    "authMethods": [],
                },
            })
        elif method == "session/new":
            sid = f"demo-acp-{next_session}"
            next_session += 1
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "sessionId": sid,
                    "configOptions": [
                        {
                            "id": "model",
                            "name": "Model",
                            "category": "model",
                            "kind": "select",
                            "currentValue": "demo-model-v1",
                            "options": [
                                {"value": "demo-model-v1", "name": "Demo Model v1"},
                            ],
                        },
                    ],
                },
            })
        elif method == "session/prompt":
            sid = params.get("sessionId", "")
            prompt_blocks = params.get("prompt") or []
            user_text = ""
            if prompt_blocks and isinstance(prompt_blocks[0], dict):
                user_text = str(prompt_blocks[0].get("text", ""))

            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "agent_thought_chunk",
                        "content": {"type": "text", "text": f"Received: {user_text}"},
                    },
                },
            })
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "agent_message_chunk",
                        "content": {
                            "type": "text",
                            "text": f"Hello from fake_acp_agent.py! You said: **{user_text}**",
                        },
                    },
                },
            })
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"stopReason": "end_turn"},
            })
        elif method == "session/close":
            send({"jsonrpc": "2.0", "id": req_id, "result": {}})
        elif req_id is not None:
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"method not found: {method}"},
            })


if __name__ == "__main__":
    main()
