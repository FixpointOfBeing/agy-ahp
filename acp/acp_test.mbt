///|
/// 在内存通道上启动一个模拟 ACP v1 服务端 + `AcpClient`，用于确定性单元测试。
async fn with_fake_acp_server(
  server_handler : async (@rpc.Endpoint) -> Unit,
  on_update? : async (@acp.SessionNotification) -> Unit,
  on_permission? : async (@acp.PermissionRequest) -> @acp.PermissionOutcome,
  test_body : async (@acp.AcpClient) -> Unit,
) -> Unit {
  let (client_frames, server_frames) = @rpc.memory_frames_pair()
  let client_ep = @rpc.Endpoint::from_memory(
    client_frames,
    timeout_ms=Some(2000),
  )
  let server_ep = @rpc.Endpoint::from_memory(
    server_frames,
    timeout_ms=Some(2000),
  )
  let client = @acp.AcpClient::from_endpoint(client_ep)

  @async.with_task_group(async fn(group) {
    group.spawn_bg(async fn() { server_handler(server_ep) })
    group.spawn_bg(async fn() { client.run(on_update?, on_permission?) })
    defer {
      client_frames.close()
      server_frames.close()
    }
    test_body(client)
  })
}

///|
test "parse_initialize_result and parse_new_session_result match agy acp 1.6.4 payloads" {
  let init_json = Json::object({
    "protocolVersion": Json::number(1.0),
    "agentCapabilities": Json::object({ "loadSession": Json::boolean(true) }),
    "agentInfo": Json::object({
      "name": Json::string("Antigravity ACP Server"),
      "version": Json::string("1.6.4"),
    }),
    "authMethods": Json::array([
      Json::object({
        "id": Json::string("oauth-personal"),
        "name": Json::string("Continue with Google"),
      }),
    ]),
  })
  let init_res = @acp.parse_initialize_result(init_json)
  assert_eq(init_res.protocol_version, 1)
  assert_eq(init_res.load_session, true)
  assert_eq(
    init_res.agent_info,
    Some(@acp.AgentInfo::{
      name: "Antigravity ACP Server",
      version: Some("1.6.4"),
    }),
  )
  assert_eq(init_res.auth_methods.length(), 1)
  assert_eq(init_res.auth_methods[0].id, "oauth-personal")

  let new_sess_json = Json::object({
    "sessionId": Json::string("sess-123"),
    "models": Json::object({
      "currentModelId": Json::string("gemini-4-neon-high"),
      "availableModels": Json::array([
        Json::object({
          "modelId": Json::string("gemini-4-neon-high"),
          "name": Json::string("Gemini Neon (High)"),
        }),
      ]),
    }),
    "modes": Json::object({
      "currentModeId": Json::string("default"),
      "availableModes": Json::array([
        Json::object({
          "id": Json::string("default"),
          "name": Json::string("Default"),
          "description": Json::string("Ask before edits"),
        }),
      ]),
    }),
    "configOptions": Json::array([
      Json::object({
        "id": Json::string("model"),
        "name": Json::string("Model"),
        "category": Json::string("model"),
        "type": Json::string("select"),
        "currentValue": Json::string("gemini-4-neon"),
        "options": Json::array([
          Json::object({
            "value": Json::string("gemini-4-neon"),
            "name": Json::string("Gemini Neon"),
          }),
        ]),
      }),
    ]),
  })
  let sess = @acp.parse_new_session_result(new_sess_json)
  assert_eq(sess.session_id, "sess-123")
  assert_eq(sess.current_model_id, Some("gemini-4-neon-high"))
  assert_eq(sess.models.length(), 1)
  assert_eq(sess.current_mode_id, Some("default"))
  assert_eq(sess.modes.length(), 1)
  assert_eq(sess.config_options.length(), 1)
  assert_eq(sess.config_options[0].category, Some("model"))
}

///|
test "parse_session_notification parses chunks, tools, usage, and info updates" {
  let msg = @acp.parse_session_notification(
    Some(
      Json::object({
        "sessionId": Json::string("s1"),
        "update": Json::object({
          "sessionUpdate": Json::string("agent_message_chunk"),
          "content": Json::object({
            "type": Json::string("text"),
            "text": Json::string("hello"),
          }),
        }),
      }),
    ),
  )
  assert_eq(
    msg,
    Some(@acp.SessionNotification::{
      session_id: "s1",
      update: @acp.SessionUpdate::AgentMessageChunk("hello"),
    }),
  )

  let thought = @acp.parse_session_notification(
    Some(
      Json::object({
        "sessionId": Json::string("s1"),
        "update": Json::object({
          "sessionUpdate": Json::string("agent_thought_chunk"),
          "content": Json::object({
            "type": Json::string("text"),
            "text": Json::string("thinking..."),
          }),
        }),
      }),
    ),
  )
  assert_eq(
    thought,
    Some(@acp.SessionNotification::{
      session_id: "s1",
      update: @acp.SessionUpdate::AgentThoughtChunk("thinking..."),
    }),
  )

  let usage = @acp.parse_session_notification(
    Some(
      Json::object({
        "sessionId": Json::string("s1"),
        "update": Json::object({
          "sessionUpdate": Json::string("usage_update"),
          "used": Json::number(1200.0),
          "size": Json::number(1000000.0),
          "_meta": Json::object({
            "antigravity": Json::object({
              "turnUsage": Json::object({
                "inputTokens": Json::number(300.0),
                "outputTokens": Json::number(90.0),
              }),
            }),
          }),
        }),
      }),
    ),
  )
  assert_eq(
    usage,
    Some(@acp.SessionNotification::{
      session_id: "s1",
      update: @acp.SessionUpdate::UsageUpdate(@acp.UsageEvent::{
        used: Some(1200L),
        size: Some(1000000L),
        input_tokens: Some(300L),
        output_tokens: Some(90L),
      }),
    }),
  )
}

///|
async test "AcpClient runs initialize, authenticate, new_session, streaming prompt, and bidirectional permission" {
  let updates : @aqueue.Queue[@acp.SessionNotification] = @aqueue.Queue(
    kind=Unbounded,
  )
  let seen_cancelled : Array[String] = []
  let seen_permission_outcome : Array[Json] = []

  with_fake_acp_server(
    async fn(server_ep) {
      server_ep.run(
        on_request=async fn(meth, _params) {
          match meth {
            "initialize" =>
              Json::object({
                "protocolVersion": Json::number(1.0),
                "authMethods": Json::array([
                  Json::object({
                    "id": Json::string("oauth-personal"),
                    "name": Json::string("Google"),
                  }),
                ]),
              })
            "authenticate" => Json::object({})
            "session/new" =>
              Json::object({ "sessionId": Json::string("acp-s1") })
            "session/prompt" => {
              server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-s1"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("agent_thought_chunk"),
                    "content": Json::object({
                      "type": Json::string("text"),
                      "text": Json::string("plan"),
                    }),
                  }),
                }),
              )
              // 模拟服务端在 prompt 进行中反向发 session/request_permission
              let perm = server_ep.call(
                "session/request_permission",
                params=Json::object({
                  "sessionId": Json::string("acp-s1"),
                  "toolCall": Json::object({
                    "toolCallId": Json::string("tc-1"),
                    "title": Json::string("Run ls"),
                    "name": Json::string("run_command"),
                  }),
                  "options": Json::array([
                    Json::object({
                      "optionId": Json::string("allow-once"),
                      "name": Json::string("Allow once"),
                      "kind": Json::string("allow_once"),
                    }),
                    Json::object({
                      "optionId": Json::string("reject-once"),
                      "name": Json::string("Reject"),
                      "kind": Json::string("reject_once"),
                    }),
                  ]),
                }),
              )
              seen_permission_outcome.push(perm)

              server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-s1"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("agent_message_chunk"),
                    "content": Json::object({
                      "type": Json::string("text"),
                      "text": Json::string("Done!"),
                    }),
                  }),
                }),
              )
              Json::object({ "stopReason": Json::string("end_turn") })
            }
            "session/set_config_option" =>
              Json::object({ "configOptions": Json::array([]) })
            "session/set_model" | "session/set_mode" | "session/close" =>
              Json::object({})
            _ => @rpc.method_not_found_error(meth)
          }
        },
        on_notify=fn(meth, params) {
          if meth == "session/cancel" &&
            params is Some(Object(obj)) &&
            obj.get("sessionId") is Some(String(sid)) {
            seen_cancelled.push(sid)
          }
        },
      )
    },
    on_update=(note) => { let _ = updates.try_put(note) },
    on_permission=(req) => {
      assert_eq(req.tool_call_id, "tc-1")
      @acp.PermissionOutcome::Selected(req.options[0].option_id)
    },
    async fn(client) {
      let init_res = client.initialize()
      assert_eq(init_res.auth_methods[0].id, "oauth-personal")
      client.authenticate("oauth-personal")

      let sess = client.new_session("/tmp")
      assert_eq(sess.session_id, "acp-s1")

      let stop = client.prompt("acp-s1", "list files")
      assert_eq(stop, "end_turn")

      let u1 = updates.get()
      assert_eq(u1.update, @acp.SessionUpdate::AgentThoughtChunk("plan"))
      let u2 = updates.get()
      assert_eq(u2.update, @acp.SessionUpdate::AgentMessageChunk("Done!"))

      assert_eq(
        seen_permission_outcome,
        [
          Json::object({
            "outcome": Json::object({
              "outcome": Json::string("selected"),
              "optionId": Json::string("allow-once"),
            }),
          }),
        ],
      )

      let _ = client.set_config_option("acp-s1", "model", "gemini-4-neon")
      client.set_model("acp-s1", "gemini-4-neon-high")
      client.set_mode("acp-s1", "plan")
      client.cancel("acp-s1")
      client.close_session("acp-s1")
      assert_eq(seen_cancelled, ["acp-s1"])
    },
  )
}

///|
async test "AcpClient works over OS pipe NDJSON lines framing" {
  // 用真实操作系统管道验证 Endpoint::from_lines 按行分隔的 NDJSON 帧收发
  let (c_read, s_write) = @pipe.pipe()
  let (s_read, c_write) = @pipe.pipe()
  defer {
    c_write.close()
    s_write.close()
    c_read.close()
    s_read.close()
  }
  let client_ep = @rpc.Endpoint::from_lines(
    c_read,
    c_write,
    timeout_ms=Some(2000),
  )
  let server_ep = @rpc.Endpoint::from_lines(
    s_read,
    s_write,
    timeout_ms=Some(2000),
  )
  let client = @acp.AcpClient::from_endpoint(client_ep)

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() {
      server_ep.run(
        on_request=(meth, _params) => {
          match meth {
            "initialize" =>
              Json::object({ "protocolVersion": Json::number(1.0) })
            "session/new" =>
              Json::object({ "sessionId": Json::string("pipe-s1") })
            _ => @rpc.method_not_found_error(meth)
          }
        },
      )
    })
    group.spawn_bg(no_wait=true, async fn() { client.run() })

    let init_res = client.initialize()
    assert_eq(init_res.protocol_version, 1)
    let sess = client.new_session("/workspace")
    assert_eq(sess.session_id, "pipe-s1")
    group.return_immediately(())
  })
}

///|
test "parse_session_notification handles tool_call, config_option_update, mode, and session_info" {
  let tc = @acp.parse_session_notification(
    Some(
      Json::object({
        "sessionId": Json::string("s1"),
        "update": Json::object({
          "sessionUpdate": Json::string("tool_call"),
          "toolCallId": Json::string("tc-9"),
          "name": Json::string("read_file"),
          "title": Json::string("Read README"),
          "status": Json::string("pending"),
        }),
      }),
    ),
  )
  assert_true(tc is Some({ update: @acp.SessionUpdate::ToolCall(_), .. }))

  let mode = @acp.parse_session_notification(
    Some(
      Json::object({
        "sessionId": Json::string("s1"),
        "update": Json::object({
          "sessionUpdate": Json::string("current_mode_update"),
          "currentModeId": Json::string("plan"),
        }),
      }),
    ),
  )
  assert_eq(
    mode,
    Some(@acp.SessionNotification::{
      session_id: "s1",
      update: @acp.SessionUpdate::CurrentModeUpdate("plan"),
    }),
  )

  let info = @acp.parse_session_notification(
    Some(
      Json::object({
        "sessionId": Json::string("s1"),
        "update": Json::object({
          "sessionUpdate": Json::string("session_info_update"),
          "title": Json::string("Refactor parser"),
        }),
      }),
    ),
  )
  assert_eq(
    info,
    Some(@acp.SessionNotification::{
      session_id: "s1",
      update: @acp.SessionUpdate::SessionInfoUpdate(Some("Refactor parser")),
    }),
  )
}

///|
test "parse_permission_request rejects missing required fields with ProtocolError" {
  let failed : Bool = try {
    let _ = @acp.parse_permission_request(
      Some(Json::object({ "sessionId": Json::string("s1") })),
    )
    false
  } catch {
    @acp.ProtocolError(_) => true
  }
  assert_true(failed)
}
