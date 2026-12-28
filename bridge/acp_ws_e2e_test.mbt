///|
/// 真实模拟 ACP v1 子进程 WebSocket 端到端测试：
/// `@ahp_ws.with_ws_client` ↔ `@ahp_ws.AhpServer` ↔ `@bridge.new_acp_host` ↔ `python3` ACP v1 子进程。

///|
fn simulated_acp_python_script() -> String {
  let script =
    #|import json, sys
    #|
    #|sys.stdin.reconfigure(encoding="utf-8")
    #|sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    #|
    #|seq = 0
    #|modes = {}
    #|
    #|def send(obj):
    #|    sys.stdout.write(json.dumps(obj) + "\n")
    #|    sys.stdout.flush()
    #|
    #|def read_msg():
    #|    line = sys.stdin.readline()
    #|    return json.loads(line) if line else None
    #|
    #|while True:
    #|    msg = read_msg()
    #|    if msg is None:
    #|        break
    #|    mid = msg.get("id")
    #|    meth = msg.get("method")
    #|    params = msg.get("params") or {}
    #|    if meth == "initialize":
    #|        send({"jsonrpc": "2.0", "id": mid, "result": {
    #|            "protocolVersion": 1,
    #|            "agentInfo": {"name": "fake-acp", "version": "1.0.0"},
    #|            "authMethods": [{"id": "mock-oauth", "name": "Mock OAuth"}],
    #|        }})
    #|    elif meth == "authenticate":
    #|        send({"jsonrpc": "2.0", "id": mid, "result": {}})
    #|    elif meth == "session/new":
    #|        seq += 1
    #|        sid = f"py-sess-{seq}"
    #|        modes[sid] = "ask"
    #|        send({"jsonrpc": "2.0", "id": mid, "result": {
    #|            "sessionId": sid,
    #|            "configOptions": [
    #|                {"id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": "model-a",
    #|                 "options": [{"value": "model-a", "name": "Model A"}, {"value": "model-b", "name": "Model B"}]},
    #|                {"id": "mode", "name": "Mode", "category": "mode", "type": "select", "currentValue": "ask",
    #|                 "options": [{"value": "ask", "name": "Ask"}, {"value": "plan", "name": "Plan"}]},
    #|            ],
    #|        }})
    #|    elif meth == "session/set_config_option":
    #|        sid = params.get("sessionId")
    #|        if params.get("configId") == "mode":
    #|            modes[sid] = params.get("value", "ask")
    #|        send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": []}})
    #|    elif meth == "session/close":
    #|        send({"jsonrpc": "2.0", "id": mid, "result": {}})
    #|    elif meth == "session/prompt":
    #|        sid = params.get("sessionId")
    #|        blocks = params.get("prompt") or []
    #|        user_text = blocks[0].get("text", "") if blocks else ""
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "planning..."}},
    #|        }})
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {"sessionUpdate": "tool_call", "toolCallId": "tc-e2e", "name": "shell", "title": "echo hi", "status": "pending", "rawInput": {"cmd": "echo hi"}},
    #|        }})
    #|        send({"jsonrpc": "2.0", "id": "perm-1", "method": "session/request_permission", "params": {
    #|            "sessionId": sid,
    #|            "toolCall": {"toolCallId": "tc-e2e", "name": "shell", "title": "echo hi"},
    #|            "options": [{"optionId": "allow", "name": "Allow", "kind": "allow_once"}, {"optionId": "deny", "name": "Deny", "kind": "reject_once"}],
    #|        }})
    #|        resp = read_msg()
    #|        outcome = ((resp or {}).get("result") or {}).get("outcome") or {}
    #|        approved = outcome.get("optionId") == "allow"
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {"sessionUpdate": "tool_call_update", "toolCallId": "tc-e2e", "status": "in_progress"},
    #|        }})
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {"sessionUpdate": "tool_call_update", "toolCallId": "tc-e2e", "status": "completed" if approved else "failed", "rawOutput": "hi" if approved else "denied"},
    #|        }})
    #|        reply = f"mode={modes.get(sid, 'ask')} ok={approved} text={user_text}"
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": reply}},
    #|        }})
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {"sessionUpdate": "usage_update", "used": 120, "size": 10000, "inputTokens": 30, "outputTokens": 12},
    #|        }})
    #|        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
    #|    elif mid is not None:
    #|        send({"jsonrpc": "2.0", "id": mid, "result": {}})
    #|
  script
}

///|
#cfg(platform="windows")
fn python_command() -> String {
  "python"
}

///|
#cfg(not(platform="windows"))
fn python_command() -> String {
  "python3"
}

///|
async test "with_ws_client + AhpServer + new_acp_host bridges spawned simulated ACP v1 subprocess end-to-end" {
  let cwd_uri = @ahp_host.path_to_file_uri(@env.current_dir().unwrap_or("."))
  // 用 base64 编码脚本再传给 `python -u -c`，彻底规避 Windows CreateProcess 对多行引号参数的转义问题
  let script_b64 = @ahp_host.encode_base64(
    @utf8.encode(simulated_acp_python_script()),
  )
  let host = @bridge.new_acp_host(
    command=python_command(),
    args=["-u", "-c", "import base64;exec(base64.b64decode('\{script_b64}'))"],
    provider="sim-acp",
    display_name="Simulated ACP",
    auth_method="mock-oauth",
    default_directory=cwd_uri,
  )
  let srv = @ahp_ws.AhpServer::bind(
    @ahp_ws.ServerConfig::{
      host: "127.0.0.1",
      port: 0,
      ws_path: "/ahp",
      auth_token: None,
      allowed_origins: [],
      wire_tap: false,
      on_log: None,
    },
    host,
  )
  defer srv.close()
  let port = srv.port()
  let actions : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
    kind=Unbounded,
  )

  @async.with_timeout(30_000, async fn() {
    @async.with_task_group(async fn(group) {
      group.spawn_bg(no_wait=true, async fn() { srv.run() })

      @ahp_ws.with_ws_client(
        "ws://127.0.0.1:\{port}/ahp",
        client_id="ws-acp-e2e",
        on_action=env => { let _ = actions.try_put(env) },
        async fn(client) {
          let _ = client.initialize(protocol_versions=["1.0.0"])
          client.create_session("sim-acp:/e2e-1", provider="sim-acp")

          let resolved = client.resolve_session_config()
          guard resolved.values is Object(vals) else {
            abort("expected values")
          }
          assert_eq(vals.get("mode"), Some(Json::string("ask")))

          let sess = @ahp.SessionState::from_json(
            client.subscribe("sim-acp:/e2e-1").state,
          )
          let chat_uri = sess.default_chat
          let mut local_chat = @ahp.ChatState::from_json(
            client.subscribe(chat_uri).state,
          )

          let _ = client.dispatch(
            "sim-acp:/e2e-1",
            @ahp.action_session_config_changed(
              Json::object({ "mode": Json::string("plan") }),
            ),
          )
          let _ = client.start_turn(chat_uri, "e2e-t1", "hello real acp")

          let mut ready_count = 0
          for ;; {
            let env = actions.get()
            if env.channel == chat_uri {
              local_chat = @ahp.reduce_chat(local_chat, env.action)
              if env.action is Object(act) &&
                act.get("type") is Some(String(kind)) {
                if kind == "chat/toolCallReady" {
                  ready_count += 1
                  let _ = client.confirm_tool_call(
                    chat_uri,
                    "e2e-t1",
                    "tc-e2e",
                    true,
                    selected_option_id="allow",
                  )
                } else if kind == "chat/turnComplete" {
                  break
                }
              }
            }
          }

          assert_eq(ready_count, 1)
          assert_eq(local_chat.turns.length(), 1)
          assert_eq(local_chat.turns[0].response_parts.length(), 3)
          assert_true(local_chat.turns[0].usage is Some(_))
          assert_eq(
            local_chat.turns[0].response_parts[2],
            @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{
              id: "part-2",
              content: "mode=plan ok=True text=hello real acp",
            }),
          )

          let server_chat = @ahp.ChatState::from_json(
            client.subscribe(chat_uri).state,
          )
          assert_eq(local_chat.turns, server_chat.turns)
          client.dispose_session("sim-acp:/e2e-1")
        },
      )

      group.return_immediately(())
    })
  })
}

///|
fn failing_auth_acp_python_script() -> String {
  let lines : Array[String] = [
    "import json, sys",
    "sys.stdin.reconfigure(encoding='utf-8')",
    "sys.stdout.reconfigure(encoding='utf-8', newline='\\n')",
    "for raw in sys.stdin:",
    "    raw = raw.strip()",
    "    if not raw: continue",
    "    msg = json.loads(raw)",
    "    rid, meth = msg.get('id'), msg.get('method')",
    "    if meth == 'initialize':",
    "        resp = {'jsonrpc': '2.0', 'id': rid, 'result': {'protocolVersion': 1, 'authMethods': [{'id': 'oauth-personal', 'name': 'OAuth'}]}}",
    "    elif meth == 'authenticate':",
    "        resp = {'jsonrpc': '2.0', 'id': rid, 'error': {'code': -32001, 'message': 'OAuth token expired'}}",
    "    else:",
    "        resp = {'jsonrpc': '2.0', 'id': rid, 'result': None}",
    "    sys.stdout.write(json.dumps(resp) + '\\n')",
    "    sys.stdout.flush()",
  ]
  lines.join("\n")
}

///|
async test "strict_startup authenticates and loads models before server bind, and raises on auth failure" {
  let cwd_uri = @ahp_host.path_to_file_uri(@env.current_dir().unwrap_or("."))

  // 1) 正常认证：start_background 返回时已同步真实模型，且回调收到各阶段文案
  let ok_b64 = @ahp_host.encode_base64(
    @utf8.encode(simulated_acp_python_script()),
  )
  let ok_stages : Array[String] = []
  let ok_host = @bridge.new_acp_host(
    command=python_command(),
    args=["-u", "-c", "import base64;exec(base64.b64decode('\{ok_b64}'))"],
    provider="sim-acp",
    display_name="Simulated ACP",
    auth_method="mock-oauth",
    default_directory=cwd_uri,
    strict_startup=true,
    startup_timeout_ms=15_000,
    on_startup_stage=s => ok_stages.push(s),
  )
  @async.with_timeout(20_000, async fn() {
    ok_host.with_background_group(auto_start=false, async fn() {
      ok_host.start_background()
      let root = @ahp.RootState::from_json(ok_host.root_snapshot().state)
      assert_eq(root.agents[0].models.length(), 2)
      assert_eq(root.agents[0].models[0].id, "model-a")
      assert_eq(root.agents[0].models[1].id, "model-b")
    })
  })
  assert_true(ok_stages.iter().any(s => s.contains("Authenticating")))
  assert_true(ok_stages.iter().any(s => s.contains("Loading models")))

  // 2) 认证失败：strict_startup 直接抛出 AcpStartupError，阻止后续绑定端口
  let fail_b64 = @ahp_host.encode_base64(
    @utf8.encode(failing_auth_acp_python_script()),
  )
  let fail_host = @bridge.new_acp_host(
    command=python_command(),
    args=["-u", "-c", "import base64;exec(base64.b64decode('\{fail_b64}'))"],
    provider="sim-acp",
    display_name="Simulated ACP",
    auth_method="oauth-personal",
    default_directory=cwd_uri,
    strict_startup=true,
    startup_timeout_ms=15_000,
  )
  let failed_msg : String? = @async.with_timeout(20_000, async fn() {
    try {
      fail_host.with_background_group(auto_start=false, async fn() {
        fail_host.start_background()
      })
      None
    } catch {
      @bridge.AcpStartupError(msg) => Some(msg)
      err => raise err
    }
  })
  assert_true(
    match failed_msg {
      Some(msg) => msg.contains("OAuth token expired")
      None => false
    },
  )
}
