///|
/// ACP ↔ AHP 桥接层白盒测试：使用内存帧通道驱动真实 `AcpClient` + `AhpHost`，
/// 通过顶部公共测试夹具（`WbHarness`）消除建连与初始化样板，使每条测试只聚焦单一协议行为。

///|
priv struct WbHarness {
  host : AhpHost
  ahp_client : @rpc.Endpoint
  acp_client : @acp.AcpClient
  notices : @aqueue.Queue[(String, Json?)]
}

///|
fn new_wb_acp_session(
  acp_client : @acp.AcpClient,
  acp_session_id : String,
  model_config_id? : String,
  current_model_id? : String,
  config_option_ids~ : Set[String] = Set([]),
  mode_uses_legacy~ : Bool = false,
) -> AcpChatSession {
  AcpChatSession::{
    client: acp_client,
    acp_session_id,
    markdown_part_id: None,
    reasoning_part_id: None,
    model_config_id,
    current_model_id,
    config_option_ids,
    mode_uses_legacy,
    tool_titles: {},
    tool_inputs: {},
    started_tools: Set([]),
    running_tools: Set([]),
    pending_permissions: {},
  }
}

///|
/// 从 `subscribe` 返回结果中提取 `snapshot.state` 对象，避免测试里写多层嵌套 `guard`。
fn unwrap_snapshot_state(sub_result : Json) -> Map[String, Json] {
  guard sub_result is Object(root) else { abort("subscribe result not object") }
  guard root.get("snapshot") is Some(Object(snap)) else {
    abort("missing snapshot")
  }
  guard snap.get("state") is Some(Object(state)) else {
    abort("missing snapshot.state")
  }
  state
}

///|
/// 从广播通知 `(meth, params)` 中提取 `(action.type, action_object)`。
fn unwrap_action_notice(
  meth : String,
  params : Json?,
) -> (String, Map[String, Json])? {
  if meth != "action" {
    return None
  }
  guard params is Some(Object(env_obj)) else { return None }
  guard env_obj.get("action") is Some(Object(act_obj)) else { return None }
  guard act_obj.get("type") is Some(String(kind)) else { return None }
  Some((kind, act_obj))
}

///|
/// 启动一套内存态 `AhpHost` + `AcpClient` + 模拟 ACP 服务端，并在测试体结束后统一关闭所有通道。
async fn with_wb_harness(
  on_acp_request : async (String, Json?, @rpc.Endpoint) -> Json,
  body : async (WbHarness) -> Unit,
) -> Unit {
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
    group.spawn_bg(no_wait=true, async fn() {
      acp_client.run(
        on_update=async fn(note) { host.route_acp_update(note) },
        on_permission=async fn(req) { host.route_acp_permission(req) },
      )
    })
    group.spawn_bg(no_wait=true, async fn() {
      acp_server.run(
        on_request=async fn(meth, params) {
          on_acp_request(meth, params, acp_server)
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

    body(WbHarness::{ host, ahp_client, acp_client, notices })

    ahp_c.close()
    ahp_s.close()
    acp_c.close()
    acp_s.close()
    group.return_immediately(())
  })
}

///|
/// 在 `WbHarness` 中创建并订阅一个会话及其默认 Chat，同时绑定给定的 `AcpChatSession`。
async fn WbHarness::setup_bound_chat(
  self : WbHarness,
  session_uri : String,
  acp_sess : AcpChatSession,
) -> (String, ChatRecord) {
  let _ = self.ahp_client.call(
    "createSession",
    params=Json::object({ "channel": Json::string(session_uri) }),
  )
  let sub_session = self.ahp_client.call(
    "subscribe",
    params=Json::object({ "channel": Json::string(session_uri) }),
  )
  let session_state = unwrap_snapshot_state(sub_session)
  guard session_state.get("defaultChat") is Some(String(chat_uri)) else {
    abort("missing defaultChat")
  }
  let _ = self.ahp_client.call(
    "subscribe",
    params=Json::object({ "channel": Json::string(chat_uri) }),
  )
  guard self.host.chats.get(chat_uri) is Some(chat_rec) else {
    abort("missing ChatRecord")
  }
  chat_rec.acp_session = Some(acp_sess)
  self.host.acp_session_to_chat[acp_sess.acp_session_id] = chat_uri
  (chat_uri, chat_rec)
}

///|
fn make_turn_started_params(
  chat_uri : String,
  seq : Double,
  turn_id : String,
  text : String,
  model_id? : String,
) -> Json {
  let msg : Map[String, Json] = Map([
    ("text", Json::string(text)),
    ("origin", Json::object({ "kind": Json::string("user") })),
  ])
  if model_id is Some(id) {
    msg["model"] = Json::object({ "id": Json::string(id) })
  }
  Json::object({
    "channel": Json::string(chat_uri),
    "clientSeq": Json::number(seq),
    "action": Json::object({
      "type": Json::string("chat/turnStarted"),
      "turnId": Json::string(turn_id),
      "startedAt": Json::string("2026-12-27T16:00:00.000Z"),
      "message": Json::object(msg),
    }),
  })
}

///|
async test "ACP bridge pending tool -> permission -> confirmed -> in_progress -> complete emits single Ready and persists snapshot" {
  let seen_perm_outcome : Array[Json] = []

  with_wb_harness(
    async fn(meth, _params, acp_server) {
      if meth != "session/prompt" {
        @rpc.method_not_found_error(meth)
      }
      acp_server.notify(
        "session/update",
        params=Json::object({
          "sessionId": Json::string("acp-wb-1"),
          "update": Json::object({
            "sessionUpdate": Json::string("session_info_update"),
            "title": Json::string("Inspect workspace"),
          }),
        }),
      )
      acp_server.notify(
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
      // pending 工具调用带 rawInput：绝不抢发 confirmed="not-needed"
      acp_server.notify(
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
      let outcome = acp_server.call(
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
      // 批准后推送 in_progress：不应重复发 toolCallReady
      acp_server.notify(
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
      acp_server.notify(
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
      acp_server.notify(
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
      acp_server.notify(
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
    },
    async fn(h) {
      let acp_sess = new_wb_acp_session(h.acp_client, "acp-wb-1")
      let (chat_uri, _) = h.setup_bound_chat("ahp-session:/wb-1", acp_sess)
      h.ahp_client.notify(
        "unsubscribe",
        params=Json::object({ "channel": Json::string("ahp-session:/wb-1") }),
      )

      h.ahp_client.notify(
        "dispatchAction",
        params=make_turn_started_params(chat_uri, 1.0, "t-wb-1", "list files"),
      )

      let mut ready_count = 0
      for ;; {
        let (meth, params) = h.notices.get()
        if unwrap_action_notice(meth, params) is Some((kind, act_o)) {
          if kind == "chat/toolCallReady" {
            ready_count += 1
            assert_true(act_o.get("options") is Some(Array(_)))
            assert_eq(act_o.get("confirmed"), None)
            h.ahp_client.notify(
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
          } else if kind == "chat/turnComplete" {
            break
          }
        }
      }

      assert_eq(ready_count, 1)
      assert_eq(seen_perm_outcome.length(), 1)

      let final_state = unwrap_snapshot_state(
        h.ahp_client.call(
          "subscribe",
          params=Json::object({ "channel": Json::string(chat_uri) }),
        ),
      )
      guard final_state.get("turns") is Some(Array(turns)) &&
        turns.length() == 1 &&
        turns[0] is Object(turn_obj) &&
        turn_obj.get("responseParts") is Some(Array(parts)) else {
        abort("expected 1 completed turn in final snapshot")
      }
      assert_eq(parts.length(), 3)
      assert_true(turn_obj.get("usage") is Some(Object(_)))
      assert_eq(final_state.get("title"), Some(Json::string("Inspect workspace")))
    },
  )
}

///|
async test "ACP bridge auto-running tool emits single not-needed toolCallReady and completes" {
  with_wb_harness(
    async fn(meth, _params, acp_server) {
      if meth != "session/prompt" {
        @rpc.method_not_found_error(meth)
      }
      acp_server.notify(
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
      acp_server.notify(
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
      acp_server.notify(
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
    },
    async fn(h) {
      let acp_sess = new_wb_acp_session(h.acp_client, "acp-wb-2")
      let (chat_uri, _) = h.setup_bound_chat("ahp-session:/wb-2", acp_sess)

      h.ahp_client.notify(
        "dispatchAction",
        params=make_turn_started_params(chat_uri, 1.0, "t-wb-2", "read moon.mod"),
      )

      let mut ready_count = 0
      let mut complete_count = 0
      for ;; {
        let (meth, params) = h.notices.get()
        if unwrap_action_notice(meth, params) is Some((kind, act_o)) {
          if kind == "chat/toolCallReady" {
            ready_count += 1
            assert_eq(act_o.get("confirmed"), Some(Json::string("not-needed")))
          } else if kind == "chat/toolCallComplete" {
            complete_count += 1
          } else if kind == "chat/turnComplete" {
            break
          }
        }
      }
      assert_eq(ready_count, 1)
      assert_eq(complete_count, 1)
    },
  )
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
test "percent_decode_path and require_file_uri_path handle spaces and UTF-8 URIs" {
  assert_eq(
    require_file_uri_path("file:///home/user/my%20repo?x=1#top"),
    "/home/user/my repo",
  )
  assert_eq(require_file_uri_path("file://localhost/tmp/test"), "/tmp/test")
  assert_eq(
    require_file_uri_path(
      "vscode-agent-host://127.0.0.1%3A8765/home/a%20b?_ah=xyz",
    ),
    "/home/a b",
  )
  assert_eq(
    require_file_uri_path(
      "file:///tmp/%E4%B8%AD%E6%96%87%E6%96%87%E4%BB%B6.txt",
    ),
    "/tmp/中文文件.txt",
  )
  assert_eq(
    require_file_uri_path("file:///tmp/%F0%9F%9A%80/demo%201.md"),
    "/tmp/🚀/demo 1.md",
  )
}

///|
async test "ACP bridge skips redundant set_config_option and switches only when model changes" {
  let model_switches : Array[String] = []

  with_wb_harness(
    (meth, params, _acp_server) => {
      match meth {
        "session/set_config_option" => {
          if params is Some(Object(o)) && o.get("value") is Some(String(v)) {
            model_switches.push(v)
          }
          Json::object({ "configOptions": Json::array([]) })
        }
        "session/prompt" =>
          Json::object({ "stopReason": Json::string("end_turn") })
        _ => @rpc.method_not_found_error(meth)
      }
    },
    async fn(h) {
      let acp_sess = new_wb_acp_session(
        h.acp_client,
        "acp-m1",
        model_config_id="model",
        current_model_id="gemini-4-neon",
      )
      let (chat_uri, _) = h.setup_bound_chat("ahp-session:/wb-m", acp_sess)

      // Turn 1：请求当前同款模型 → 不应触发 set_config_option
      h.ahp_client.notify(
        "dispatchAction",
        params=make_turn_started_params(
          chat_uri,
          1.0,
          "tm-1",
          "same model",
          model_id="gemini-4-neon",
        ),
      )
      for ;; {
        let (m, p) = h.notices.get()
        if unwrap_action_notice(m, p) is Some(("chat/turnComplete", _)) {
          break
        }
      }
      assert_eq(model_switches, [])

      // Turn 2：切换到新模型 → 触发一次 set_config_option
      h.ahp_client.notify(
        "dispatchAction",
        params=make_turn_started_params(
          chat_uri,
          2.0,
          "tm-2",
          "new model",
          model_id="claude-sonnet-5-5",
        ),
      )
      for ;; {
        let (m, p) = h.notices.get()
        if unwrap_action_notice(m, p) is Some(("chat/turnComplete", _)) {
          break
        }
      }
      assert_eq(model_switches, ["claude-sonnet-5-5"])
    },
  )
}

///|
async test "ACP bridge maps prompt RPC failure to chat/error with readable message" {
  with_wb_harness(
    (meth, _params, _acp_server) => {
      if meth == "session/prompt" {
        @rpc.rpc_error(@rpc.internal_error, "upstream quota exceeded")
      }
      @rpc.method_not_found_error(meth)
    },
    async fn(h) {
      let acp_sess = new_wb_acp_session(h.acp_client, "acp-err")
      let (chat_uri, chat_rec) = h.setup_bound_chat(
        "ahp-session:/wb-err",
        acp_sess,
      )

      h.ahp_client.notify(
        "dispatchAction",
        params=make_turn_started_params(chat_uri, 1.0, "t-err-1", "trigger error"),
      )

      for ;; {
        let (m, p) = h.notices.get()
        if unwrap_action_notice(m, p) is Some(("chat/error", _)) {
          break
        }
      }
      assert_eq(chat_rec.state.status, @ahp.status_error)
      assert_eq(chat_rec.state.turns.length(), 1)
      assert_eq(chat_rec.state.turns[0].state, @ahp.TurnState::Error)
      guard chat_rec.state.turns[0].response_parts[0] is @ahp.ResponsePart::Error(
        err_part
      ) else {
        abort("expected Error response part")
      }
      assert_true(err_part.stringify().contains("upstream quota exceeded"))
    },
  )
}

///|
async test "ACP bridge exposes non-model configOptions and forwards session/configChanged" {
  let received_updates : Array[(String, String)] = []
  let received_modes : Array[String] = []
  let synced : @aqueue.Queue[String] = @aqueue.Queue(kind=Unbounded)

  with_wb_harness(
    (meth, params, _acp_server) => {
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
          if params is Some(Object(o)) && o.get("modeId") is Some(String(m)) {
            received_modes.push(m)
            let _ = synced.try_put("mode:\{m}")
          }
          Json::object({})
        }
        _ => @rpc.method_not_found_error(meth)
      }
    },
    async fn(h) {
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
      let (option_ids, mode_uses_legacy) = h.host.sync_config_from_acp(sess_res)
      assert_false(mode_uses_legacy)
      assert_true(option_ids.contains("mode"))
      assert_true(option_ids.contains("thought_level"))
      assert_false(option_ids.contains("model"))

      let resolved = h.ahp_client.call(
        "resolveSessionConfig",
        params=Json::object({
          "channel": Json::string("ahp-root://"),
          "config": Json::object({ "thought_level": Json::string("low") }),
        }),
      )
      guard resolved is Object(ro) &&
        ro.get("schema") is Some(Object(sc)) &&
        sc.get("properties") is Some(Object(props)) &&
        ro.get("values") is Some(Object(vals)) else {
        abort("expected schema.properties and values")
      }
      assert_true(props.contains("mode"))
      assert_true(props.contains("thought_level"))
      assert_false(props.contains("model"))
      assert_eq(vals.get("mode"), Some(Json::string("ask")))
      assert_eq(vals.get("thought_level"), Some(Json::string("low")))

      let acp_sess = new_wb_acp_session(
        h.acp_client,
        "acp-cfg-1",
        model_config_id="model",
        current_model_id="gemini-4-neon",
        config_option_ids=option_ids,
        mode_uses_legacy~,
      )
      let (_, chat_rec) = h.setup_bound_chat("ahp-session:/wb-cfg", acp_sess)

      // mode 转发至 ACP，VS Code 内部键 sensitiveEditLocations 被忽略
      h.ahp_client.notify(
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

      // 旧式 modes.availableModes 回退路径转发 session/set_mode
      let legacy_res = @acp.NewSessionResult::{
        session_id: "acp-legacy",
        config_options: [],
        models: [],
        current_model_id: None,
        modes: [
          @acp.ModeOption::{ id: "code", name: "Code", description: None },
          @acp.ModeOption::{
            id: "architect",
            name: "Architect",
            description: None,
          },
        ],
        current_mode_id: Some("code"),
      }
      let (legacy_ids, is_legacy) = h.host.sync_config_from_acp(legacy_res)
      assert_true(is_legacy)
      chat_rec.acp_session = Some(
        new_wb_acp_session(
          h.acp_client,
          "acp-legacy",
          config_option_ids=legacy_ids,
          mode_uses_legacy=is_legacy,
        ),
      )
      h.ahp_client.notify(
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
    },
  )
}
