///|
/// 白盒端到端测试：用内存通道驱动真实 `AcpClient` + `AhpHost`，
/// 精确验证 #1（无多余 toolCallReady）与 #2（工具调用与用量完整写入 ChatState 快照）。
async test "ACP bridge pending tool -> permission -> confirmed -> in_progress -> complete emits single Ready and persists snapshot" {
  let host = AhpHost::new_mock(default_directory="file:///workspace")
  let (ahp_client_frames, ahp_server_frames) = @rpc.memory_frames_pair()
  let ahp_client = @rpc.Endpoint::from_memory(
    ahp_client_frames,
    timeout_ms=Some(2000),
  )
  let ahp_server = @rpc.Endpoint::from_memory(
    ahp_server_frames,
    timeout_ms=Some(2000),
  )

  let (acp_client_frames, acp_server_frames) = @rpc.memory_frames_pair()
  let acp_client_ep = @rpc.Endpoint::from_memory(
    acp_client_frames,
    timeout_ms=Some(2000),
  )
  let acp_server_ep = @rpc.Endpoint::from_memory(
    acp_server_frames,
    timeout_ms=Some(2000),
  )
  let acp_client = @acp.AcpClient::from_endpoint(acp_client_ep)

  let notices : @aqueue.Queue[(String, Json?)] = @aqueue.Queue(kind=Unbounded)
  let seen_perm_outcome : Array[Json] = []

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(ahp_server) })
    group.spawn_bg(no_wait=true, async fn() {
      ahp_client.run(
        on_notify=(meth, params) => { let _ = notices.try_put((meth, params)) },
      )
    })
    group.spawn_bg(no_wait=true, async fn() {
      acp_client.run(
        on_update=async fn(note) { host.route_acp_update(note) },
        on_permission=async fn(req) { host.route_acp_permission(req) },
      )
    })
    group.spawn_bg(no_wait=true, async fn() {
      acp_server_ep.run(
        on_request=async fn(meth, _params) {
          match meth {
            "session/prompt" => {
              // 1. 标题更新 + 思考分片
              acp_server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-wb-1"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("session_info_update"),
                    "title": Json::string("Inspect workspace"),
                  }),
                }),
              )
              acp_server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-wb-1"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("agent_thought_chunk"),
                    "content": Json::object({
                      "type": Json::string("text"),
                      "text": Json::string("need to run ls"),
                    }),
                  }),
                }),
              )
              // 2. pending 工具调用带 rawInput —— 绝不抢发 toolCallReady(not-needed)
              acp_server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-wb-1"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("tool_call"),
                    "toolCallId": Json::string("tc-1"),
                    "name": Json::string("run_command"),
                    "title": Json::string("ls -la"),
                    "status": Json::string("pending"),
                    "rawInput": Json::object({ "cmd": Json::string("ls -la") }),
                  }),
                }),
              )
              // 3. 反向发权限审批请求
              let outcome = acp_server_ep.call(
                "session/request_permission",
                params=Json::object({
                  "sessionId": Json::string("acp-wb-1"),
                  "toolCall": Json::object({
                    "toolCallId": Json::string("tc-1"),
                    "name": Json::string("run_command"),
                    "title": Json::string("ls -la"),
                    "rawInput": Json::object({ "cmd": Json::string("ls -la") }),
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
              seen_perm_outcome.push(outcome)
              // 4. 批准后 ACP 推送 in_progress —— 不应再重复发 toolCallReady
              acp_server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-wb-1"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("tool_call_update"),
                    "toolCallId": Json::string("tc-1"),
                    "status": Json::string("in_progress"),
                  }),
                }),
              )
              // 5. 工具完成 + 回复正文 + 用量
              acp_server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-wb-1"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("tool_call_update"),
                    "toolCallId": Json::string("tc-1"),
                    "status": Json::string("completed"),
                    "rawOutput": Json::string("README.md"),
                  }),
                }),
              )
              acp_server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-wb-1"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("agent_message_chunk"),
                    "content": Json::object({
                      "type": Json::string("text"),
                      "text": Json::string("Found README.md"),
                    }),
                  }),
                }),
              )
              acp_server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-wb-1"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("usage_update"),
                    "used": Json::number(500.0),
                    "size": Json::number(100000.0),
                    "_meta": Json::object({
                      "antigravity": Json::object({
                        "turnUsage": Json::object({
                          "inputTokens": Json::number(200.0),
                          "outputTokens": Json::number(40.0),
                        }),
                      }),
                    }),
                  }),
                }),
              )
              Json::object({ "stopReason": Json::string("end_turn") })
            }
            _ => @rpc.method_not_found_error(meth)
          }
        },
      )
    })

    let _ = ahp_client.call(
      "initialize",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "clientId": Json::string("wb-client"),
        "protocolVersions": Json::array([Json::string("1.0.0")]),
      }),
    )
    let _ = ahp_client.call(
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-session:/wb-1") }),
    )
    let sub_s = ahp_client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/wb-1") }),
    )
    guard sub_s is Object(so) &&
      so.get("snapshot") is Some(Object(sn)) &&
      sn.get("state") is Some(Object(st)) &&
      st.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }
    ahp_client.notify(
      "unsubscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/wb-1") }),
    )
    let _ = ahp_client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )

    // 将内存 AcpClient 绑定到该 ChatRecord
    guard host.chats.get(chat_uri) is Some(chat_rec) else {
      abort("missing chat record")
    }
    let acp_sess = AcpChatSession::{
      client: acp_client,
      acp_session_id: "acp-wb-1",
      markdown_part_id: None,
      reasoning_part_id: None,
      model_config_id: None,
      current_model_id: None,
      config_option_ids: Set([]),
      mode_uses_legacy: false,
      tool_titles: {},
      tool_inputs: {},
      started_tools: Set([]),
      running_tools: Set([]),
      pending_permissions: {},
    }
    chat_rec.acp_session = Some(acp_sess)
    host.acp_session_to_chat["acp-wb-1"] = chat_uri

    // 启动 Turn
    ahp_client.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(1.0),
        "action": Json::object({
          "type": Json::string("chat/turnStarted"),
          "turnId": Json::string("t-wb-1"),
          "startedAt": Json::string("2026-12-27T15:50:00.000Z"),
          "message": Json::object({
            "text": Json::string("list files"),
            "origin": Json::object({ "kind": Json::string("user") }),
          }),
        }),
      }),
    )

    let mut ready_count = 0
    for ;; {
      let (meth, params) = notices.get()
      if meth == "action" &&
        params is Some(Object(env_o)) &&
        env_o.get("action") is Some(Object(act_o)) &&
        act_o.get("type") is Some(String(t)) {
        if t == "chat/toolCallReady" {
          ready_count += 1
          // 唯一一次 toolCallReady 必须带 options 且不带 confirmed
          assert_true(act_o.get("options") is Some(Array(_)))
          assert_eq(act_o.get("confirmed"), None)
          // 模拟用户在 VS Code 点击 Allow
          ahp_client.notify(
            "dispatchAction",
            params=Json::object({
              "channel": Json::string(chat_uri),
              "clientSeq": Json::number(2.0),
              "action": Json::object({
                "type": Json::string("chat/toolCallConfirmed"),
                "turnId": Json::string("t-wb-1"),
                "toolCallId": Json::string("tc-1"),
                "approved": Json::boolean(true),
                "confirmed": Json::string("user-action"),
                "selectedOptionId": Json::string("allow"),
              }),
            }),
          )
        } else if t == "chat/turnComplete" {
          break
        }
      }
    }

    // 关键断言 #1：整个 pending → 审批 → in_progress → completed 过程只发了 1 次 toolCallReady！
    assert_eq(ready_count, 1)
    assert_eq(seen_perm_outcome.length(), 1)

    // 关键断言 #2：重新 subscribe 拉取快照，Reasoning / ToolCall / Markdown / usage 全部完整保留！
    let final_sub = ahp_client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )
    guard final_sub is Object(fso) &&
      fso.get("snapshot") is Some(Object(fsn)) &&
      fsn.get("state") is Some(Object(fst)) &&
      fst.get("turns") is Some(Array(turns)) &&
      turns.length() == 1 &&
      turns[0] is Object(turn_obj) &&
      turn_obj.get("responseParts") is Some(Array(parts)) else {
      abort("expected final snapshot with 1 completed turn")
    }
    assert_eq(parts.length(), 3)
    assert_true(turn_obj.get("usage") is Some(Object(_)))
    assert_eq(fst.get("title"), Some(Json::string("Inspect workspace")))

    ahp_client_frames.close()
    ahp_server_frames.close()
    acp_client_frames.close()
    acp_server_frames.close()
    group.return_immediately(())
  })
}

///|
/// 白盒测试：非待审批的工具（直接 in_progress → completed）只发一次 confirmed="not-needed" 的 toolCallReady。
async test "ACP bridge auto-running tool emits single not-needed toolCallReady and completes" {
  let host = AhpHost::new_mock(default_directory="file:///workspace")
  let (ahp_client_frames, ahp_server_frames) = @rpc.memory_frames_pair()
  let ahp_client = @rpc.Endpoint::from_memory(
    ahp_client_frames,
    timeout_ms=Some(2000),
  )
  let ahp_server = @rpc.Endpoint::from_memory(
    ahp_server_frames,
    timeout_ms=Some(2000),
  )

  let (acp_client_frames, acp_server_frames) = @rpc.memory_frames_pair()
  let acp_client_ep = @rpc.Endpoint::from_memory(
    acp_client_frames,
    timeout_ms=Some(2000),
  )
  let acp_server_ep = @rpc.Endpoint::from_memory(
    acp_server_frames,
    timeout_ms=Some(2000),
  )
  let acp_client = @acp.AcpClient::from_endpoint(acp_client_ep)
  let notices : @aqueue.Queue[(String, Json?)] = @aqueue.Queue(kind=Unbounded)

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(ahp_server) })
    group.spawn_bg(no_wait=true, async fn() {
      ahp_client.run(
        on_notify=(meth, params) => { let _ = notices.try_put((meth, params)) },
      )
    })
    group.spawn_bg(no_wait=true, async fn() {
      acp_client.run(on_update=async fn(note) { host.route_acp_update(note) })
    })
    group.spawn_bg(no_wait=true, async fn() {
      acp_server_ep.run(
        on_request=async fn(meth, _params) {
          match meth {
            "session/prompt" => {
              acp_server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-wb-2"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("tool_call"),
                    "toolCallId": Json::string("tc-auto"),
                    "name": Json::string("read_file"),
                    "title": Json::string("Read moon.mod"),
                    "status": Json::string("in_progress"),
                  }),
                }),
              )
              acp_server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-wb-2"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("tool_call_update"),
                    "toolCallId": Json::string("tc-auto"),
                    "status": Json::string("in_progress"),
                  }),
                }),
              )
              acp_server_ep.notify(
                "session/update",
                params=Json::object({
                  "sessionId": Json::string("acp-wb-2"),
                  "update": Json::object({
                    "sessionUpdate": Json::string("tool_call_update"),
                    "toolCallId": Json::string("tc-auto"),
                    "status": Json::string("completed"),
                    "rawOutput": Json::string("name = \"agy-ahp\""),
                  }),
                }),
              )
              Json::object({ "stopReason": Json::string("end_turn") })
            }
            _ => @rpc.method_not_found_error(meth)
          }
        },
      )
    })

    let _ = ahp_client.call(
      "initialize",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "clientId": Json::string("wb-client-2"),
        "protocolVersions": Json::array([Json::string("1.0.0")]),
      }),
    )
    let _ = ahp_client.call(
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-session:/wb-2") }),
    )
    let sub_s = ahp_client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/wb-2") }),
    )
    guard sub_s is Object(so) &&
      so.get("snapshot") is Some(Object(sn)) &&
      sn.get("state") is Some(Object(st)) &&
      st.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }
    let _ = ahp_client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )

    guard host.chats.get(chat_uri) is Some(chat_rec) else {
      abort("missing chat record")
    }
    chat_rec.acp_session = Some(AcpChatSession::{
      client: acp_client,
      acp_session_id: "acp-wb-2",
      markdown_part_id: None,
      reasoning_part_id: None,
      model_config_id: None,
      current_model_id: None,
      config_option_ids: Set([]),
      mode_uses_legacy: false,
      tool_titles: {},
      tool_inputs: {},
      started_tools: Set([]),
      running_tools: Set([]),
      pending_permissions: {},
    })
    host.acp_session_to_chat["acp-wb-2"] = chat_uri

    ahp_client.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(1.0),
        "action": Json::object({
          "type": Json::string("chat/turnStarted"),
          "turnId": Json::string("t-wb-2"),
          "startedAt": Json::string("2026-12-27T15:51:00.000Z"),
          "message": Json::object({
            "text": Json::string("read moon.mod"),
            "origin": Json::object({ "kind": Json::string("user") }),
          }),
        }),
      }),
    )

    let mut ready_count = 0
    let mut complete_count = 0
    for ;; {
      let (meth, params) = notices.get()
      if meth == "action" &&
        params is Some(Object(env_o)) &&
        env_o.get("action") is Some(Object(act_o)) &&
        act_o.get("type") is Some(String(t)) {
        if t == "chat/toolCallReady" {
          ready_count += 1
          assert_eq(act_o.get("confirmed"), Some(Json::string("not-needed")))
        } else if t == "chat/toolCallComplete" {
          complete_count += 1
        } else if t == "chat/turnComplete" {
          break
        }
      }
    }
    assert_eq(ready_count, 1)
    assert_eq(complete_count, 1)

    ahp_client_frames.close()
    ahp_server_frames.close()
    acp_client_frames.close()
    acp_server_frames.close()
    group.return_immediately(())
  })
}

///|
test "encode_base64 matches RFC 4648 standard test vectors" {
  assert_eq(encode_base64(b""), "")
  assert_eq(encode_base64(b"f"), "Zg==")
  assert_eq(encode_base64(b"fo"), "Zm8=")
  assert_eq(encode_base64(b"foo"), "Zm9v")
  assert_eq(encode_base64(b"foob"), "Zm9vYg==")
  assert_eq(encode_base64(b"fooba"), "Zm9vYmE=")
  assert_eq(encode_base64(b"foobar"), "Zm9vYmFy")
}

///|
test "percent_decode_path and require_file_uri_path handle spaces and wrapped URIs" {
  assert_eq(
    require_file_uri_path("file:///home/user/my%20repo?x=1#top"),
    "/home/user/my repo",
  )
  assert_eq(
    require_file_uri_path("file://localhost/tmp/test"),
    "/tmp/test",
  )
  assert_eq(
    require_file_uri_path("vscode-agent-host://127.0.0.1%3A8765/home/a%20b?_ah=xyz"),
    "/home/a b",
  )
  // 多字节 UTF-8 百分号编码（如 VS Code 传入的中文路径与 Emoji 路径）
  assert_eq(
    require_file_uri_path("file:///tmp/%E4%B8%AD%E6%96%87%E6%96%87%E4%BB%B6.txt"),
    "/tmp/中文文件.txt",
  )
  assert_eq(
    require_file_uri_path("file:///tmp/%F0%9F%9A%80/demo%201.md"),
    "/tmp/🚀/demo 1.md",
  )
}

///|
async test "ACP bridge skips redundant set_config_option and switches only when model changes" {
  let host = AhpHost::new_mock(default_directory="file:///workspace")
  let (ahp_c, ahp_s) = @rpc.memory_frames_pair()
  let ahp_client = @rpc.Endpoint::from_memory(ahp_c, timeout_ms=Some(2000))
  let ahp_server = @rpc.Endpoint::from_memory(ahp_s, timeout_ms=Some(2000))
  let (acp_c, acp_s) = @rpc.memory_frames_pair()
  let acp_client = @acp.AcpClient::from_endpoint(
    @rpc.Endpoint::from_memory(acp_c, timeout_ms=Some(2000)),
  )
  let acp_server = @rpc.Endpoint::from_memory(acp_s, timeout_ms=Some(2000))

  let notices : @aqueue.Queue[(String, Json?)] = @aqueue.Queue(kind=Unbounded)
  let model_switches : Array[String] = []

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(ahp_server) })
    group.spawn_bg(no_wait=true, async fn() {
      ahp_client.run(
        on_notify=(meth, params) => { let _ = notices.try_put((meth, params)) },
      )
    })
    group.spawn_bg(no_wait=true, async fn() { acp_client.run() })
    group.spawn_bg(no_wait=true, async fn() {
      acp_server.run(
        on_request=(meth, params) => {
          match meth {
            "session/set_config_option" => {
              if params is Some(Object(o)) &&
                o.get("value") is Some(String(v)) {
                model_switches.push(v)
              }
              Json::object({ "configOptions": Json::array([]) })
            }
            "session/prompt" =>
              Json::object({ "stopReason": Json::string("end_turn") })
            _ => @rpc.method_not_found_error(meth)
          }
        },
      )
    })

    let _ = ahp_client.call(
      "initialize",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "clientId": Json::string("wb-model"),
        "protocolVersions": Json::array([Json::string("1.0.0")]),
      }),
    )
    let _ = ahp_client.call(
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-session:/wb-m") }),
    )
    let sub_s = ahp_client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/wb-m") }),
    )
    guard sub_s is Object(so) &&
      so.get("snapshot") is Some(Object(sn)) &&
      sn.get("state") is Some(Object(st)) &&
      st.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }
    let _ = ahp_client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )
    guard host.chats.get(chat_uri) is Some(chat_rec) else {
      abort("missing chat")
    }
    chat_rec.acp_session = Some(AcpChatSession::{
      client: acp_client,
      acp_session_id: "acp-m1",
      markdown_part_id: None,
      reasoning_part_id: None,
      model_config_id: Some("model"),
      current_model_id: Some("gemini-4-neon"),
      config_option_ids: Set([]),
      mode_uses_legacy: false,
      tool_titles: {},
      tool_inputs: {},
      started_tools: Set([]),
      running_tools: Set([]),
      pending_permissions: {},
    })

    // Turn 1：请求当前相同模型 gemini-4-neon → 不应触发 set_config_option
    ahp_client.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(1.0),
        "action": Json::object({
          "type": Json::string("chat/turnStarted"),
          "turnId": Json::string("tm-1"),
          "startedAt": Json::string("2026-12-27T16:00:00.000Z"),
          "message": Json::object({
            "text": Json::string("same model"),
            "origin": Json::object({ "kind": Json::string("user") }),
            "model": Json::object({ "id": Json::string("gemini-4-neon") }),
          }),
        }),
      }),
    )
    for ;; {
      let (_, p) = notices.get()
      if p is Some(Object(e)) &&
        e.get("action") is Some(Object(a)) &&
        a.get("type") == Some(Json::string("chat/turnComplete")) {
        break
      }
    }
    assert_eq(model_switches, [])

    // Turn 2：切换到新模型 claude-sonnet-5-5 → 触发一次 set_config_option
    ahp_client.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(2.0),
        "action": Json::object({
          "type": Json::string("chat/turnStarted"),
          "turnId": Json::string("tm-2"),
          "startedAt": Json::string("2026-12-27T16:01:00.000Z"),
          "message": Json::object({
            "text": Json::string("new model"),
            "origin": Json::object({ "kind": Json::string("user") }),
            "model": Json::object({ "id": Json::string("claude-sonnet-5-5") }),
          }),
        }),
      }),
    )
    for ;; {
      let (_, p) = notices.get()
      if p is Some(Object(e)) &&
        e.get("action") is Some(Object(a)) &&
        a.get("type") == Some(Json::string("chat/turnComplete")) {
        break
      }
    }
    assert_eq(model_switches, ["claude-sonnet-5-5"])

    ahp_c.close()
    ahp_s.close()
    acp_c.close()
    acp_s.close()
    group.return_immediately(())
  })
}

///|
async test "ACP bridge maps prompt RPC failure to chat/error and Error status" {
  let host = AhpHost::new_mock(default_directory="file:///workspace")
  let (ahp_c, ahp_s) = @rpc.memory_frames_pair()
  let ahp_client = @rpc.Endpoint::from_memory(ahp_c, timeout_ms=Some(2000))
  let ahp_server = @rpc.Endpoint::from_memory(ahp_s, timeout_ms=Some(2000))
  let (acp_c, acp_s) = @rpc.memory_frames_pair()
  let acp_client = @acp.AcpClient::from_endpoint(
    @rpc.Endpoint::from_memory(acp_c, timeout_ms=Some(2000)),
  )
  let acp_server = @rpc.Endpoint::from_memory(acp_s, timeout_ms=Some(2000))
  let notices : @aqueue.Queue[(String, Json?)] = @aqueue.Queue(kind=Unbounded)

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(ahp_server) })
    group.spawn_bg(no_wait=true, async fn() {
      ahp_client.run(
        on_notify=(meth, params) => { let _ = notices.try_put((meth, params)) },
      )
    })
    group.spawn_bg(no_wait=true, async fn() { acp_client.run() })
    group.spawn_bg(no_wait=true, async fn() {
      acp_server.run(
        on_request=(meth, _params) => {
          match meth {
            "session/prompt" =>
              @rpc.rpc_error(@rpc.internal_error, "upstream quota exceeded")
            _ => @rpc.method_not_found_error(meth)
          }
        },
      )
    })

    let _ = ahp_client.call(
      "initialize",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "clientId": Json::string("wb-err"),
        "protocolVersions": Json::array([Json::string("1.0.0")]),
      }),
    )
    let _ = ahp_client.call(
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-session:/wb-err") }),
    )
    let sub_s = ahp_client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/wb-err") }),
    )
    guard sub_s is Object(so) &&
      so.get("snapshot") is Some(Object(sn)) &&
      sn.get("state") is Some(Object(st)) &&
      st.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }
    let _ = ahp_client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )
    guard host.chats.get(chat_uri) is Some(chat_rec) else {
      abort("missing chat")
    }
    chat_rec.acp_session = Some(AcpChatSession::{
      client: acp_client,
      acp_session_id: "acp-err",
      markdown_part_id: None,
      reasoning_part_id: None,
      model_config_id: None,
      current_model_id: None,
      config_option_ids: Set([]),
      mode_uses_legacy: false,
      tool_titles: {},
      tool_inputs: {},
      started_tools: Set([]),
      running_tools: Set([]),
      pending_permissions: {},
    })

    ahp_client.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(1.0),
        "action": Json::object({
          "type": Json::string("chat/turnStarted"),
          "turnId": Json::string("t-err-1"),
          "startedAt": Json::string("2026-12-27T16:02:00.000Z"),
          "message": Json::object({
            "text": Json::string("trigger error"),
            "origin": Json::object({ "kind": Json::string("user") }),
          }),
        }),
      }),
    )

    let mut saw_error = false
    for ;; {
      let (_, p) = notices.get()
      if p is Some(Object(e)) &&
        e.get("action") is Some(Object(a)) &&
        a.get("type") == Some(Json::string("chat/error")) {
        saw_error = true
        break
      }
    }
    assert_true(saw_error)
    assert_eq(chat_rec.state.status, @ahp.status_error)
    assert_eq(chat_rec.state.turns.length(), 1)
    assert_eq(chat_rec.state.turns[0].state, @ahp.TurnState::Error)
    // 验证 @moonjrpc.Failed 展开为真实错误码和消息，而非类型名
    guard chat_rec.state.turns[0].response_parts[0] is @ahp.ResponsePart::Error(
      err_part
    ) else {
      abort("expected Error response part")
    }
    assert_true(err_part.stringify().contains("upstream quota exceeded"))

    ahp_c.close()
    ahp_s.close()
    acp_c.close()
    acp_s.close()
    group.return_immediately(())
  })
}

///|
async test "ACP bridge exposes non-model configOptions and forwards session/configChanged" {
  let host = AhpHost::new_mock(default_directory="file:///workspace")
  let (ahp_c, ahp_s) = @rpc.memory_frames_pair()
  let ahp_client = @rpc.Endpoint::from_memory(ahp_c, timeout_ms=Some(2000))
  let ahp_server = @rpc.Endpoint::from_memory(ahp_s, timeout_ms=Some(2000))
  let (acp_c, acp_s) = @rpc.memory_frames_pair()
  let acp_client = @acp.AcpClient::from_endpoint(
    @rpc.Endpoint::from_memory(acp_c, timeout_ms=Some(2000)),
  )
  let acp_server = @rpc.Endpoint::from_memory(acp_s, timeout_ms=Some(2000))

  let received_updates : Array[(String, String)] = []
  let received_modes : Array[String] = []
  let synced = @aqueue.Queue(kind=Unbounded)

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(ahp_server) })
    group.spawn_bg(no_wait=true, async fn() { ahp_client.run() })
    group.spawn_bg(no_wait=true, async fn() { acp_client.run() })
    group.spawn_bg(no_wait=true, async fn() {
      acp_server.run(
        on_request=(meth, params) => {
          match meth {
            "session/set_config_option" => {
              if params is Some(Object(o)) &&
                o.get("configId") is Some(String(k)) &&
                o.get("value") is Some(String(v)) {
                received_updates.push((k, v))
                let _ = synced.try_put("config:\{k}=\{v}")
              }
              Json::object({ "configOptions": Json::array([]) })
            }
            "session/set_mode" => {
              if params is Some(Object(o)) &&
                o.get("modeId") is Some(String(m)) {
                received_modes.push(m)
                let _ = synced.try_put("mode:\{m}")
              }
              Json::object({})
            }
            _ => @rpc.method_not_found_error(meth)
          }
        },
      )
    })

    // 模拟 ACP session/new 返回 model + mode + thought_level 三项 configOptions
    let sess_res = @acp.NewSessionResult::{
      session_id: "acp-cfg-1",
      config_options: [
        @acp.ConfigOption::{
          id: "model",
          name: "Model",
          category: Some("model"),
          kind: "select",
          current_value: "gemini-4-neon",
          options: [
            @acp.ConfigOptionValue::{
              value: "gemini-4-neon",
              name: "Gemini Neon",
              description: None,
            },
          ],
        },
        @acp.ConfigOption::{
          id: "mode",
          name: "Mode",
          category: Some("mode"),
          kind: "select",
          current_value: "ask",
          options: [
            @acp.ConfigOptionValue::{
              value: "ask",
              name: "Ask",
              description: Some("Ask before actions"),
            },
            @acp.ConfigOptionValue::{
              value: "plan",
              name: "Plan",
              description: Some("Plan before coding"),
            },
          ],
        },
        @acp.ConfigOption::{
          id: "thought_level",
          name: "Thinking",
          category: Some("thought_level"),
          kind: "select",
          current_value: "medium",
          options: [
            @acp.ConfigOptionValue::{
              value: "low",
              name: "Low",
              description: None,
            },
            @acp.ConfigOptionValue::{
              value: "medium",
              name: "Medium",
              description: None,
            },
          ],
        },
      ],
      models: [],
      current_model_id: None,
      modes: [],
      current_mode_id: None,
    }
    let (option_ids, mode_uses_legacy) = host.sync_config_from_acp(sess_res)
    assert_false(mode_uses_legacy)
    assert_true(option_ids.contains("mode"))
    assert_true(option_ids.contains("thought_level"))
    assert_false(option_ids.contains("model"))

    let _ = ahp_client.call(
      "initialize",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "clientId": Json::string("wb-cfg"),
        "protocolVersions": Json::array([Json::string("1.0.0")]),
      }),
    )

    // resolveSessionConfig 应返回 mode / thought_level 的 schema 和默认值，并合并客户端覆盖项
    let resolved = ahp_client.call(
      "resolveSessionConfig",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "config": Json::object({ "thought_level": Json::string("low") }),
      }),
    )
    guard resolved is Object(ro) &&
      ro.get("schema") is Some(Object(schema_obj)) &&
      schema_obj.get("properties") is Some(Object(props)) &&
      ro.get("values") is Some(Object(vals)) else {
      abort("expected schema.properties and values in resolveSessionConfig")
    }
    assert_true(props.contains("mode"))
    assert_true(props.contains("thought_level"))
    assert_false(props.contains("model"))
    assert_eq(vals.get("mode"), Some(Json::string("ask")))
    assert_eq(vals.get("thought_level"), Some(Json::string("low")))

    // 创建会话并绑定内存 AcpChatSession
    let _ = ahp_client.call(
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-session:/wb-cfg") }),
    )
    let sub_s = ahp_client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/wb-cfg") }),
    )
    guard sub_s is Object(so) &&
      so.get("snapshot") is Some(Object(sn)) &&
      sn.get("state") is Some(Object(st)) &&
      st.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }
    guard host.chats.get(chat_uri) is Some(chat_rec) else {
      abort("missing chat")
    }
    chat_rec.acp_session = Some(AcpChatSession::{
      client: acp_client,
      acp_session_id: "acp-cfg-1",
      markdown_part_id: None,
      reasoning_part_id: None,
      model_config_id: Some("model"),
      current_model_id: Some("gemini-4-neon"),
      config_option_ids: option_ids,
      mode_uses_legacy,
      tool_titles: {},
      tool_inputs: {},
      started_tools: Set([]),
      running_tools: Set([]),
      pending_permissions: {},
    })

    // 发送 session/configChanged：mode 应转发到 ACP，sensitiveEditLocations 应被忽略
    ahp_client.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string("ahp-session:/wb-cfg"),
        "clientSeq": Json::number(1.0),
        "action": Json::object({
          "type": Json::string("session/configChanged"),
          "config": Json::object({
            "mode": Json::string("plan"),
            "sensitiveEditLocations": Json::boolean(true),
          }),
        }),
      }),
    )
    assert_eq(synced.get(), "config:mode=plan")
    assert_eq(received_updates, [("mode", "plan")])

    // 再测旧式 modes 回退路径：无 configOptions，仅返回 modes.availableModes
    let legacy_res = @acp.NewSessionResult::{
      session_id: "acp-legacy",
      config_options: [],
      models: [],
      current_model_id: None,
      modes: [
        @acp.ModeOption::{ id: "code", name: "Code", description: None },
        @acp.ModeOption::{ id: "architect", name: "Architect", description: None },
      ],
      current_mode_id: Some("code"),
    }
    let (legacy_ids, is_legacy) = host.sync_config_from_acp(legacy_res)
    assert_true(is_legacy)
    assert_true(legacy_ids.contains("mode"))
    chat_rec.acp_session = Some(AcpChatSession::{
      client: acp_client,
      acp_session_id: "acp-legacy",
      markdown_part_id: None,
      reasoning_part_id: None,
      model_config_id: None,
      current_model_id: None,
      config_option_ids: legacy_ids,
      mode_uses_legacy: is_legacy,
      tool_titles: {},
      tool_inputs: {},
      started_tools: Set([]),
      running_tools: Set([]),
      pending_permissions: {},
    })
    ahp_client.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string("ahp-session:/wb-cfg"),
        "clientSeq": Json::number(2.0),
        "action": Json::object({
          "type": Json::string("session/configChanged"),
          "config": Json::object({ "mode": Json::string("architect") }),
        }),
      }),
    )
    assert_eq(synced.get(), "mode:architect")
    assert_eq(received_modes, ["architect"])

    ahp_c.close()
    ahp_s.close()
    acp_c.close()
    acp_s.close()
    group.return_immediately(())
  })
}
