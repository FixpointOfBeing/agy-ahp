///|
/// 纯 MoonBit 离线 WebSocket 端到端测试（零外部进程与 Python 依赖）：
/// `@ahp_ws.with_ws_client` ↔ `@ahp_ws.AhpServer` ↔ `@bridge.new_acp_host` ↔ 模拟 ACP v1 对端协程。

///|
fn json_str_field(params : Json?, key : String) -> String {
  match params {
    Some(Object(obj)) =>
      match obj.get(key) {
        Some(String(s)) => s
        _ => ""
      }
    _ => ""
  }
}

///|
fn extract_first_prompt_text(params : Json?) -> String {
  match params {
    Some(Object(obj)) =>
      match obj.get("prompt") {
        Some(Array(blocks)) if blocks.length() > 0 =>
          match blocks[0] {
            Object(block) =>
              match block.get("text") {
                Some(String(text)) => text
                _ => ""
              }
            _ => ""
          }
        _ => ""
      }
    _ => ""
  }
}

///|
fn simulated_acp_connector(
  fail_auth~ : Bool = false,
) -> (@async.TaskGroup[Unit]) -> @acp.AcpClient {
  fn(group) {
    let (client_frames, server_frames) = @rpc.memory_frames_pair()
    let server_ep = @rpc.Endpoint::from_memory(
      server_frames,
      timeout_ms=Some(5_000),
    )
    let next_seq : Ref[Int] = Ref(0)
    let modes : Map[String, String] = Map([])

    group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
      server_ep.run(on_request=async fn(meth, params) {
        match meth {
          "initialize" =>
            Json::object({
              "protocolVersion": Json::number(1.0),
              "agentInfo": Json::object({
                "name": Json::string("fake-acp"),
                "version": Json::string("1.0.0"),
              }),
              "authMethods": Json::array([
                Json::object({
                  "id": Json::string(
                    if fail_auth {
                      "oauth-personal"
                    } else {
                      "mock-oauth"
                    },
                  ),
                  "name": Json::string("Mock OAuth"),
                }),
              ]),
            })
          "authenticate" =>
            if fail_auth {
              @rpc.rpc_error(-32001, "OAuth token expired")
            } else {
              Json::object({})
            }
          "session/new" => {
            next_seq.val += 1
            let sid = "mb-sess-\{next_seq.val}"
            modes[sid] = "ask"
            Json::object({
              "sessionId": Json::string(sid),
              "configOptions": Json::array([
                Json::object({
                  "id": Json::string("model"),
                  "name": Json::string("Model"),
                  "category": Json::string("model"),
                  "type": Json::string("select"),
                  "currentValue": Json::string("model-a"),
                  "options": Json::array([
                    Json::object({
                      "value": Json::string("model-a"),
                      "name": Json::string("Model A"),
                    }),
                    Json::object({
                      "value": Json::string("model-b"),
                      "name": Json::string("Model B"),
                    }),
                  ]),
                }),
                Json::object({
                  "id": Json::string("mode"),
                  "name": Json::string("Mode"),
                  "category": Json::string("mode"),
                  "type": Json::string("select"),
                  "currentValue": Json::string("ask"),
                  "options": Json::array([
                    Json::object({
                      "value": Json::string("ask"),
                      "name": Json::string("Ask"),
                    }),
                    Json::object({
                      "value": Json::string("plan"),
                      "name": Json::string("Plan"),
                    }),
                  ]),
                }),
              ]),
            })
          }
          "session/set_config_option" => {
            let sid = json_str_field(params, "sessionId")
            if json_str_field(params, "configId") == "mode" {
              modes[sid] = json_str_field(params, "value")
            }
            Json::object({ "configOptions": Json::array([]) })
          }
          "session/close" => Json::object({})
          "session/prompt" => {
            let sid = json_str_field(params, "sessionId")
            let user_text = extract_first_prompt_text(params)
            server_ep.notify(
              "session/update",
              params=Json::object({
                "sessionId": Json::string(sid),
                "update": Json::object({
                  "sessionUpdate": Json::string("agent_thought_chunk"),
                  "content": Json::object({
                    "type": Json::string("text"),
                    "text": Json::string("planning..."),
                  }),
                }),
              }),
            )
            server_ep.notify(
              "session/update",
              params=Json::object({
                "sessionId": Json::string(sid),
                "update": Json::object({
                  "sessionUpdate": Json::string("tool_call"),
                  "toolCallId": Json::string("tc-e2e"),
                  "name": Json::string("shell"),
                  "title": Json::string("echo hi"),
                  "status": Json::string("pending"),
                  "rawInput": Json::object({ "cmd": Json::string("echo hi") }),
                }),
              }),
            )
            let perm_res = server_ep.call(
              "session/request_permission",
              params=Json::object({
                "sessionId": Json::string(sid),
                "toolCall": Json::object({
                  "toolCallId": Json::string("tc-e2e"),
                  "name": Json::string("shell"),
                  "title": Json::string("echo hi"),
                }),
                "options": Json::array([
                  Json::object({
                    "optionId": Json::string("allow"),
                    "name": Json::string("Allow"),
                    "kind": Json::string("allow_once"),
                  }),
                  Json::object({
                    "optionId": Json::string("deny"),
                    "name": Json::string("Deny"),
                    "kind": Json::string("reject_once"),
                  }),
                ]),
              }),
            )
            let approved = match perm_res {
              Object(obj) =>
                match obj.get("outcome") {
                  Some(Object(outcome)) =>
                    outcome.get("optionId") == Some(Json::string("allow"))
                  _ => false
                }
              _ => false
            }
            server_ep.notify(
              "session/update",
              params=Json::object({
                "sessionId": Json::string(sid),
                "update": Json::object({
                  "sessionUpdate": Json::string("tool_call_update"),
                  "toolCallId": Json::string("tc-e2e"),
                  "status": Json::string("in_progress"),
                }),
              }),
            )
            server_ep.notify(
              "session/update",
              params=Json::object({
                "sessionId": Json::string(sid),
                "update": Json::object({
                  "sessionUpdate": Json::string("tool_call_update"),
                  "toolCallId": Json::string("tc-e2e"),
                  "status": Json::string(
                    if approved {
                      "completed"
                    } else {
                      "failed"
                    },
                  ),
                  "rawOutput": Json::string(
                    if approved {
                      "hi"
                    } else {
                      "denied"
                    },
                  ),
                }),
              }),
            )
            let cur_mode = modes.get(sid).unwrap_or("ask")
            let ok_str = if approved { "True" } else { "False" }
            let reply = "mode=\{cur_mode} ok=\{ok_str} text=\{user_text}"
            server_ep.notify(
              "session/update",
              params=Json::object({
                "sessionId": Json::string(sid),
                "update": Json::object({
                  "sessionUpdate": Json::string("agent_message_chunk"),
                  "content": Json::object({
                    "type": Json::string("text"),
                    "text": Json::string(reply),
                  }),
                }),
              }),
            )
            server_ep.notify(
              "session/update",
              params=Json::object({
                "sessionId": Json::string(sid),
                "update": Json::object({
                  "sessionUpdate": Json::string("usage_update"),
                  "used": Json::number(120.0),
                  "size": Json::number(10000.0),
                  "inputTokens": Json::number(30.0),
                  "outputTokens": Json::number(12.0),
                }),
              }),
            )
            Json::object({ "stopReason": Json::string("end_turn") })
          }
          _ => Json::object({})
        }
      })
    })

    @acp.AcpClient::from_endpoint(
      @rpc.Endpoint::from_memory(client_frames, timeout_ms=None),
    )
  }
}

///|
async test "with_ws_client + AhpServer + new_acp_host bridges simulated ACP v1 peer over WebSocket end-to-end" {
  let cwd_uri = @ahp_host.path_to_file_uri(@env.current_dir().unwrap_or("."))
  let host = @bridge.new_acp_host(
    command="sim-acp",
    args=[],
    provider="sim-acp",
    display_name="Simulated ACP",
    auth_method="mock-oauth",
    connect_acp=simulated_acp_connector(),
    default_directory=cwd_uri,
  )
  let srv = @ahp_ws.AhpServer::bind(
    @ahp_ws.ServerConfig::{
      host: "127.0.0.1",
      port: 0,
      ws_path: "/ahp",
      auth_token: @ahp_ws.generate_auth_token(),
      allowed_origins: [],
      wire_tap: false,
      on_log: None,
    },
    host,
  )
  defer srv.close()
  let ws_url = srv.ws_url()
  let actions : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
    kind=Unbounded,
  )

  @async.with_timeout(30_000, async fn() {
    @async.with_task_group(async fn(group) {
      group.spawn_bg(no_wait=true, async fn() { srv.run() })

      @ahp_ws.with_ws_client(
        ws_url,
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
async test "strict_startup authenticates and loads models before server bind, and raises on auth failure" {
  let cwd_uri = @ahp_host.path_to_file_uri(@env.current_dir().unwrap_or("."))

  // 1) 正常认证：start_background 返回时已同步真实模型，且回调收到各阶段文案
  let ok_stages : Array[String] = []
  let ok_host = @bridge.new_acp_host(
    command="sim-acp",
    args=[],
    provider="sim-acp",
    display_name="Simulated ACP",
    auth_method="mock-oauth",
    connect_acp=simulated_acp_connector(),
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
  let fail_host = @bridge.new_acp_host(
    command="sim-acp",
    args=[],
    provider="sim-acp",
    display_name="Simulated ACP",
    auth_method="oauth-personal",
    connect_acp=simulated_acp_connector(fail_auth=true),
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
