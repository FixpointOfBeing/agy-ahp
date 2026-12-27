///|
/// 在本地回环随机端口上启动一个 `AhpServer` 并运行测试体，结束后立即停止监听循环。
async fn with_test_server(
  auth_token? : String,
  on_log? : (String) -> Unit,
  mock_chunk_delay_ms? : Int = 0,
  test_body : async (Int) -> Unit,
) -> Unit {
  let host = @bridge.AhpHost::new_mock(
    default_directory="file:///workspace",
    mock_chunk_delay_ms~,
  )
  let config = @server.ServerConfig::{
    host: "127.0.0.1",
    port: 0,
    ws_path: "/ahp",
    auth_token,
    on_log,
  }
  let srv = @server.AhpServer::bind(config, host)
  let port = srv.port()

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { srv.run() })
    test_body(port)
    group.return_immediately(())
  })
}

///|
async test "GET /healthz returns ok JSON and unknown paths return 404" {
  with_test_server(async fn(port) {
    let (res, body) = @http.get("http://127.0.0.1:\{port}/healthz")
    assert_eq(res.code, 200)
    let parsed = @json.parse(body.text())
    assert_eq(
      parsed,
      Json::object({
        "ok": Json::boolean(true),
        "serverSeq": Json::number(0.0),
      }),
    )

    let (missing, _) = @http.get("http://127.0.0.1:\{port}/unknown")
    assert_eq(missing.code, 404)
  })
}

///|
async test "WebSocket /ahp completes M1 handshake and records wire-tap logs" {
  let logs : Array[String] = []
  with_test_server(
    on_log=line => logs.push(line),
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/ahp")
      let client = @rpc.Endpoint::from_websocket(ws, timeout_ms=Some(2000))

      @async.with_task_group(async fn(group) {
        group.spawn_bg(no_wait=true, async fn() { client.run() })

        // 1. ping（握手前即可调用）
        let pong = client.call(
          "ping",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        assert_eq(pong, Json::null())

        // 2. initialize（带初始订阅 ahp-root://）
        let init_res = client.call(
          "initialize",
          params=Json::object({
            "channel": Json::string("ahp-root://"),
            "clientId": Json::string("vscode-agents-test"),
            "protocolVersions": Json::array([
              Json::string("1.2.0"),
              Json::string("1.1.0"),
            ]),
            "initialSubscriptions": Json::array([Json::string("ahp-root://")]),
          }),
        )
        guard init_res is Object(init_obj) else {
          abort("expected object initialize result")
        }
        assert_eq(init_obj.get("protocolVersion"), Some(Json::string("1.2.0")))

        // 3. listSessions
        let sessions = client.call(
          "listSessions",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        assert_eq(sessions, Json::object({ "items": Json::array([]) }))

        // 4. subscribe & unsubscribe
        let sub = client.call(
          "subscribe",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        assert_true(sub is Object(_))
        client.notify(
          "unsubscribe",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        let _ = client.call(
          "ping",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )

        ws.send_close()
        ws.close()
        group.return_immediately(())
      })
    },
  )

  // 验证抓包日志记录了连接、收帧（<-）与发帧（->）
  assert_true(logs.iter().any(line => line.contains("[ws#1] connected")))
  assert_true(logs.iter().any(line => line.contains("[ws#1 <-]")))
  assert_true(logs.iter().any(line => line.contains("[ws#1 ->]")))
}

///|
async test "WebSocket /ahp enforces optional bearer or query auth token" {
  with_test_server(
    auth_token="secret-42",
    async fn(port) {
      // 未携带令牌时升级被 401 拒绝
      let rejected : Bool = try {
        let ws = @websocket.connect("ws://127.0.0.1:\{port}/ahp")
        ws.close()
        false
      } catch {
        @websocket.HandshakeRejected(_, resp) => resp.code == 401
        _ => false
      }
      assert_true(rejected)

      // 通过 ?token= 鉴权成功
      let ws_query = @websocket.connect(
        "ws://127.0.0.1:\{port}/ahp?token=secret-42",
      )
      let c1 = @rpc.Endpoint::from_websocket(ws_query, timeout_ms=Some(2000))
      @async.with_task_group(async fn(group) {
        group.spawn_bg(no_wait=true, async fn() { c1.run() })
        let pong = c1.call(
          "ping",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        assert_eq(pong, Json::null())
        ws_query.send_close()
        ws_query.close()
        group.return_immediately(())
      })

      // 通过 Authorization: Bearer 鉴权成功
      let ws_header = @websocket.connect(
        "ws://127.0.0.1:\{port}/ahp",
        headers={ "authorization": "Bearer secret-42" },
      )
      let c2 = @rpc.Endpoint::from_websocket(ws_header, timeout_ms=Some(2000))
      @async.with_task_group(async fn(group) {
        group.spawn_bg(no_wait=true, async fn() { c2.run() })
        let pong = c2.call(
          "ping",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        assert_eq(pong, Json::null())
        ws_header.send_close()
        ws_header.close()
        group.return_immediately(())
      })
    },
  )
}

///|
async test "WebSocket /ahp streams M2 mock chat reply end-to-end" {
  with_test_server(mock_chunk_delay_ms=0, async fn(port) {
    let ws = @websocket.connect("ws://127.0.0.1:\{port}/ahp")
    let client = @rpc.Endpoint::from_websocket(ws, timeout_ms=Some(2000))
    let notices : @aqueue.Queue[(String, Json?)] = @aqueue.Queue(kind=Unbounded)

    @async.with_task_group(async fn(group) {
      group.spawn_bg(no_wait=true, async fn() {
        client.run(
          on_notify=(meth, params) => { let _ = notices.try_put((meth, params)) },
        )
      })

      let _ = client.call(
        "initialize",
        params=Json::object({
          "channel": Json::string("ahp-root://"),
          "clientId": Json::string("ws-m2-client"),
          "protocolVersions": Json::array([Json::string("1.0.0")]),
          "initialSubscriptions": Json::array([Json::string("ahp-root://")]),
        }),
      )
      let _ = client.call(
        "createSession",
        params=Json::object({ "channel": Json::string("ahp-session:/ws-1") }),
      )
      let sub_s = client.call(
        "subscribe",
        params=Json::object({ "channel": Json::string("ahp-session:/ws-1") }),
      )
      guard sub_s is Object(so) &&
        so.get("snapshot") is Some(Object(sn)) &&
        sn.get("state") is Some(Object(st)) &&
        st.get("defaultChat") is Some(String(chat_uri)) else {
        abort("missing defaultChat")
      }
      let _ = client.call(
        "subscribe",
        params=Json::object({ "channel": Json::string(chat_uri) }),
      )

      client.notify(
        "dispatchAction",
        params=Json::object({
          "channel": Json::string(chat_uri),
          "clientSeq": Json::number(1.0),
          "action": Json::object({
            "type": Json::string("chat/turnStarted"),
            "turnId": Json::string("ws-turn-1"),
            "startedAt": Json::string("2026-12-27T13:15:00.000Z"),
            "message": Json::object({
              "text": Json::string("ping over ws"),
              "origin": Json::object({ "kind": Json::string("user") }),
            }),
          }),
        }),
      )

      let mut saw_delta = false
      let mut saw_complete = false
      for ;; {
        let (meth, params) = notices.get()
        if meth == "action" &&
          params is Some(Object(env_o)) &&
          env_o.get("action") is Some(Object(act_o)) &&
          act_o.get("type") is Some(String(t)) {
          if t == "chat/delta" {
            saw_delta = true
          } else if t == "chat/turnComplete" {
            saw_complete = true
            break
          }
        }
      }
      assert_true(saw_delta)
      assert_true(saw_complete)

      ws.send_close()
      ws.close()
      group.return_immediately(())
    })
  })
}

///|
/// 真实子进程端到端测试：
/// `WebSocket client` ↔ `AhpServer` ↔ `AhpHost::new_acp` ↔ `AcpClient::spawn(python3 模拟 ACP v1 进程)`，
/// 完整覆盖预热/认证、`resolveSessionConfig`、`session/configChanged`、思考分片、工具审批闭环、正文流式输出、用量统计与快照持久化。
async test "WebSocket /ahp bridges spawned simulated ACP v1 subprocess end-to-end" {
  let fake_acp_script =
    #|import json, sys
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
    #|    if not line:
    #|        return None
    #|    return json.loads(line)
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
    #|                {
    #|                    "id": "model",
    #|                    "name": "Model",
    #|                    "category": "model",
    #|                    "type": "select",
    #|                    "currentValue": "model-a",
    #|                    "options": [
    #|                        {"value": "model-a", "name": "Model A"},
    #|                        {"value": "model-b", "name": "Model B"},
    #|                    ],
    #|                },
    #|                {
    #|                    "id": "mode",
    #|                    "name": "Mode",
    #|                    "category": "mode",
    #|                    "type": "select",
    #|                    "currentValue": "ask",
    #|                    "options": [
    #|                        {"value": "ask", "name": "Ask"},
    #|                        {"value": "plan", "name": "Plan"},
    #|                    ],
    #|                },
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
    #|        prompt_blocks = params.get("prompt") or []
    #|        user_text = prompt_blocks[0].get("text", "") if prompt_blocks else ""
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {
    #|                "sessionUpdate": "agent_thought_chunk",
    #|                "content": {"type": "text", "text": "planning..."},
    #|            },
    #|        }})
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {
    #|                "sessionUpdate": "tool_call",
    #|                "toolCallId": "tc-e2e",
    #|                "name": "shell",
    #|                "title": "echo hi",
    #|                "status": "pending",
    #|                "rawInput": {"cmd": "echo hi"},
    #|            },
    #|        }})
    #|        send({"jsonrpc": "2.0", "id": "perm-1", "method": "session/request_permission", "params": {
    #|            "sessionId": sid,
    #|            "toolCall": {"toolCallId": "tc-e2e", "name": "shell", "title": "echo hi"},
    #|            "options": [
    #|                {"optionId": "allow", "name": "Allow", "kind": "allow_once"},
    #|                {"optionId": "deny", "name": "Deny", "kind": "reject_once"},
    #|            ],
    #|        }})
    #|        resp = read_msg()
    #|        outcome = ((resp or {}).get("result") or {}).get("outcome") or {}
    #|        approved = outcome.get("optionId") == "allow"
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {
    #|                "sessionUpdate": "tool_call_update",
    #|                "toolCallId": "tc-e2e",
    #|                "status": "in_progress",
    #|            },
    #|        }})
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {
    #|                "sessionUpdate": "tool_call_update",
    #|                "toolCallId": "tc-e2e",
    #|                "status": "completed" if approved else "failed",
    #|                "rawOutput": "hi" if approved else "denied",
    #|            },
    #|        }})
    #|        reply = f"mode={modes.get(sid, 'ask')} ok={approved} text={user_text}"
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {
    #|                "sessionUpdate": "agent_message_chunk",
    #|                "content": {"type": "text", "text": reply},
    #|            },
    #|        }})
    #|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
    #|            "sessionId": sid,
    #|            "update": {
    #|                "sessionUpdate": "usage_update",
    #|                "used": 120,
    #|                "size": 10000,
    #|                "inputTokens": 30,
    #|                "outputTokens": 12,
    #|            },
    #|        }})
    #|        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
    #|    elif mid is not None:
    #|        send({"jsonrpc": "2.0", "id": mid, "result": {}})
    #|

  let host = @bridge.AhpHost::new_acp(
    command="python3",
    args=["-u", "-c", fake_acp_script],
    provider="sim-acp",
    display_name="Simulated ACP",
    auth_method="mock-oauth",
    default_directory="file:///tmp",
  )
  let config = @server.ServerConfig::{
    host: "127.0.0.1",
    port: 0,
    ws_path: "/ahp",
    auth_token: None,
    on_log: None,
  }
  let srv = @server.AhpServer::bind(config, host)
  let port = srv.port()

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { srv.run() })

    let ws = @websocket.connect("ws://127.0.0.1:\{port}/ahp")
    let client = @rpc.Endpoint::from_websocket(ws, timeout_ms=Some(5000))
    let notices : @aqueue.Queue[(String, Json?)] = @aqueue.Queue(kind=Unbounded)
    group.spawn_bg(no_wait=true, async fn() {
      client.run(
        on_notify=(meth, params) => { let _ = notices.try_put((meth, params)) },
      )
    })

    let _ = client.call(
      "initialize",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "clientId": Json::string("ws-acp-e2e"),
        "protocolVersions": Json::array([Json::string("1.0.0")]),
        "initialSubscriptions": Json::array([Json::string("ahp-root://")]),
      }),
    )

    // 创建会话将触发真实子进程 spawn + initialize + authenticate + session/new
    let _ = client.call(
      "createSession",
      params=Json::object({
        "channel": Json::string("sim-acp:/e2e-1"),
        "provider": Json::string("sim-acp"),
      }),
    )

    // 验证从真实子进程探测出的 mode 配置项已暴露给 resolveSessionConfig
    let resolved = client.call(
      "resolveSessionConfig",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    guard resolved is Object(ro) &&
      ro.get("schema") is Some(Object(sc)) &&
      sc.get("properties") is Some(Object(props)) &&
      ro.get("values") is Some(Object(vals)) else {
      abort("expected config schema and values from spawned ACP")
    }
    assert_true(props.contains("mode"))
    assert_eq(vals.get("mode"), Some(Json::string("ask")))

    let sub_s = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("sim-acp:/e2e-1") }),
    )
    guard sub_s is Object(so) &&
      so.get("snapshot") is Some(Object(sn)) &&
      sn.get("state") is Some(Object(st)) &&
      st.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }
    let _ = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )

    // 通过 session/configChanged 将 mode 切换为 plan
    client.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string("sim-acp:/e2e-1"),
        "clientSeq": Json::number(1.0),
        "action": Json::object({
          "type": Json::string("session/configChanged"),
          "config": Json::object({ "mode": Json::string("plan") }),
        }),
      }),
    )

    // 发起对话，验证思考 + 权限审批 + 工具执行 + 回复正文（体现 mode=plan）+ 用量完整闭环
    client.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(2.0),
        "action": Json::object({
          "type": Json::string("chat/turnStarted"),
          "turnId": Json::string("e2e-t1"),
          "startedAt": Json::string("2026-12-27T16:20:00.000Z"),
          "message": Json::object({
            "text": Json::string("hello real acp"),
            "origin": Json::object({ "kind": Json::string("user") }),
          }),
        }),
      }),
    )

    let mut saw_reasoning = false
    let mut ready_count = 0
    let mut saw_tool_complete = false
    let mut saw_usage = false
    let deltas = StringBuilder()

    for ;; {
      let (meth, params) = notices.get()
      if meth == "action" &&
        params is Some(Object(env_o)) &&
        env_o.get("action") is Some(Object(act_o)) &&
        act_o.get("type") is Some(String(t)) {
        match t {
          "chat/reasoning" => saw_reasoning = true
          "chat/toolCallReady" => {
            ready_count += 1
            client.notify(
              "dispatchAction",
              params=Json::object({
                "channel": Json::string(chat_uri),
                "clientSeq": Json::number(3.0),
                "action": Json::object({
                  "type": Json::string("chat/toolCallConfirmed"),
                  "turnId": Json::string("e2e-t1"),
                  "toolCallId": Json::string("tc-e2e"),
                  "approved": Json::boolean(true),
                  "confirmed": Json::string("user-action"),
                  "selectedOptionId": Json::string("allow"),
                }),
              }),
            )
          }
          "chat/toolCallComplete" => saw_tool_complete = true
          "chat/delta" =>
            if act_o.get("content") is Some(String(s)) {
              deltas.write_string(s)
            }
          "chat/usage" => saw_usage = true
          "chat/turnComplete" => break
          _ => ()
        }
      }
    }

    assert_true(saw_reasoning)
    assert_eq(ready_count, 1)
    assert_true(saw_tool_complete)
    assert_true(saw_usage)
    assert_eq(deltas.to_string(), "mode=plan ok=True text=hello real acp")

    // 重新 subscribe 确认最终快照与流式增量完全一致
    let final_sub = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )
    guard final_sub is Object(fso) &&
      fso.get("snapshot") is Some(Object(fsn)) &&
      fsn.get("state") is Some(Object(fst)) &&
      fst.get("turns") is Some(Array(turns)) &&
      turns.length() == 1 &&
      turns[0] is Object(tobj) &&
      tobj.get("responseParts") is Some(Array(parts)) else {
      abort("expected final completed turn in snapshot")
    }
    assert_eq(parts.length(), 3)
    assert_true(tobj.get("usage") is Some(Object(_)))

    let _ = client.call(
      "disposeSession",
      params=Json::object({ "channel": Json::string("sim-acp:/e2e-1") }),
    )

    ws.send_close()
    ws.close()
    group.return_immediately(())
  })
}
