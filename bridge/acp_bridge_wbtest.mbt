///|
/// `bridge/` 白盒测试：使用内存帧通道驱动 `AcpBridge` + `@ahp_host.AhpHost` + `@ahp_client.AhpClient`，
/// 验证工具审批无重复 `toolCallReady`、自动执行工具、按需模型切换、可读异常消息以及 `configOptions` / `modes` 双向转发。

///|
priv struct WbHarness {
  bridge : AcpBridge
  host : @ahp_host.AhpHost
  ahp_client : @ahp_client.AhpClient
  acp_client : @acp.AcpClient
  actions : @aqueue.Queue[@ahp.ActionEnvelope]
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
    model_config_id,
    current_model_id,
    config_option_ids,
    mode_uses_legacy,
    tool_titles: {},
    tool_inputs: {},
    context_used: None,
    context_size: None,
    total_input_tokens: 0L,
    total_output_tokens: 0L,
    usage_updates: 0,
  }
}

///|
async fn with_wb_harness(
  on_acp_request : async (String, Json?, @rpc.Endpoint) -> Json,
  body : async (WbHarness) -> Unit,
) -> Unit {
  let bridge = AcpBridge::{
    provider: "antigravity",
    command: "mock-acp",
    args: [],
    auth_method: None,
    connect_acp: None,
    strict_startup: false,
    startup_timeout_ms: 60_000,
    on_startup_stage: None,
    start_lock: @async.Mutex::Mutex(),
    shared_acp: None,
    shared_acp_gen: 0,
    host_ref: None,
    known_models: [],
    sessions_by_chat: {},
    chat_by_acp_id: {},
  }
  let agent = @ahp.AgentInfo::{
    provider: "antigravity",
    display_name: "Antigravity",
    description: "WB Test",
    models: [
      @ahp.SessionModelInfo::{
        id: "default",
        provider: "antigravity",
        name: "Default",
        max_context_window: None,
      },
    ],
  }
  let hooks = @ahp_host.AgentHooks::{
    on_turn: async fn(ctx, req) { bridge.run_turn(ctx, req) },
    on_background_start: None,
    on_background_stop: None,
    on_session_created: None,
    on_session_config_changed: Some(async fn(_sess_uri, chat_uri, cfg_obj) {
      if bridge.host_ref is Some(host) &&
        bridge.sessions_by_chat.get(chat_uri) is Some(acp_sess) {
        bridge.apply_config_updates(host, acp_sess, cfg_obj)
      }
    }),
    on_turn_cancelled: None,
    on_chat_disposed: None,
  }
  let host = @ahp_host.AhpHost::new(
    agent,
    hooks,
    default_directory="file:///workspace",
  )
  bridge.host_ref = Some(host)

  let (ahp_c, ahp_s) = @rpc.memory_frames_pair()
  let ahp_client = @ahp_client.AhpClient::from_endpoint(
    @rpc.Endpoint::from_memory(ahp_c, timeout_ms=Some(2000)),
    client_id="wb-client",
  )
  let ahp_server = @rpc.Endpoint::from_memory(ahp_s, timeout_ms=Some(2000))

  let (acp_c, acp_s) = @rpc.memory_frames_pair()
  let acp_client = @acp.AcpClient::from_endpoint(
    @rpc.Endpoint::from_memory(acp_c, timeout_ms=Some(2000)),
  )
  let acp_server = @rpc.Endpoint::from_memory(acp_s, timeout_ms=Some(2000))
  let actions : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
    kind=Unbounded,
  )

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(ahp_server) })
    group.spawn_bg(no_wait=true, async fn() {
      ahp_client.run(on_action=env => { let _ = actions.try_put(env) })
    })
    group.spawn_bg(no_wait=true, async fn() {
      acp_client.run(
        on_update=async fn(note) { bridge.route_acp_update(note) },
        on_permission=async fn(req) { bridge.route_acp_permission(req) },
      )
    })
    group.spawn_bg(no_wait=true, async fn() {
      acp_server.run(
        on_request=async fn(meth, params) {
          on_acp_request(meth, params, acp_server)
        },
      )
    })

    let _ = ahp_client.initialize(protocol_versions=["1.0.0"])
    body(WbHarness::{ bridge, host, ahp_client, acp_client, actions })

    ahp_c.close()
    ahp_s.close()
    acp_c.close()
    acp_s.close()
    group.return_immediately(())
  })
}

///|
async fn WbHarness::setup_bound_chat(
  self : WbHarness,
  session_uri : String,
  acp_sess : AcpChatSession,
) -> String {
  self.ahp_client.create_session(session_uri)
  let sess = @ahp.SessionState::from_json(
    self.ahp_client.subscribe(session_uri).state,
  )
  let chat_uri = sess.default_chat
  let _ = self.ahp_client.subscribe(chat_uri)
  self.bridge.sessions_by_chat[chat_uri] = acp_sess
  self.bridge.chat_by_acp_id[acp_sess.acp_session_id] = chat_uri
  chat_uri
}

///|
fn action_kind(env : @ahp.ActionEnvelope) -> (String, Map[String, Json])? {
  guard env.action is Object(obj) else { return None }
  guard obj.get("type") is Some(String(kind)) else { return None }
  Some((kind, obj))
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
      let chat_uri = h.setup_bound_chat(
        "ahp-session:/wb-1",
        new_wb_acp_session(h.acp_client, "acp-wb-1"),
      )
      h.ahp_client.unsubscribe("ahp-session:/wb-1")
      let _ = h.ahp_client.start_turn(chat_uri, "t-wb-1", "list files")

      let mut ready_count = 0
      for ;; {
        let env = h.actions.get()
        if action_kind(env) is Some((kind, act_o)) {
          if kind == "chat/toolCallReady" {
            ready_count += 1
            assert_true(act_o.get("options") is Some(Array(_)))
            assert_eq(act_o.get("confirmed"), None)
            let _ = h.ahp_client.confirm_tool_call(
              chat_uri,
              "t-wb-1",
              "tc-1",
              true,
              selected_option_id="allow",
            )
          } else if kind == "chat/turnComplete" {
            break
          }
        }
      }

      assert_eq(ready_count, 1)
      assert_eq(seen_perm_outcome.length(), 1)

      let final_chat = @ahp.ChatState::from_json(
        h.ahp_client.subscribe(chat_uri).state,
      )
      assert_eq(final_chat.title, "Inspect workspace")
      assert_eq(final_chat.turns.length(), 1)
      assert_eq(final_chat.turns[0].response_parts.length(), 3)
      assert_true(final_chat.turns[0].usage is Some(_))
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
      let chat_uri = h.setup_bound_chat(
        "ahp-session:/wb-2",
        new_wb_acp_session(h.acp_client, "acp-wb-2"),
      )
      let _ = h.ahp_client.start_turn(chat_uri, "t-wb-2", "read moon.mod")

      let mut ready_count = 0
      let mut complete_count = 0
      for ;; {
        let env = h.actions.get()
        if action_kind(env) is Some((kind, act_o)) {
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
      let chat_uri = h.setup_bound_chat(
        "ahp-session:/wb-m",
        new_wb_acp_session(
          h.acp_client,
          "acp-m1",
          model_config_id="model",
          current_model_id="gemini-4-neon",
        ),
      )

      let _ = h.ahp_client.start_turn(
        chat_uri,
        "tm-1",
        "same model",
        model_id="gemini-4-neon",
      )
      for ;; {
        if action_kind(h.actions.get()) is Some(("chat/turnComplete", _)) {
          break
        }
      }
      assert_eq(model_switches, [])

      let _ = h.ahp_client.start_turn(
        chat_uri,
        "tm-2",
        "new model",
        model_id="claude-sonnet-5-5",
      )
      for ;; {
        if action_kind(h.actions.get()) is Some(("chat/turnComplete", _)) {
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
      let chat_uri = h.setup_bound_chat(
        "ahp-session:/wb-err",
        new_wb_acp_session(h.acp_client, "acp-err"),
      )
      let _ = h.ahp_client.start_turn(chat_uri, "t-err-1", "trigger error")

      for ;; {
        if action_kind(h.actions.get()) is Some(("chat/error", _)) {
          break
        }
      }
      let chat = @ahp.ChatState::from_json(
        h.ahp_client.subscribe(chat_uri).state,
      )
      assert_eq(chat.status, @ahp.status_error)
      assert_eq(chat.turns[0].state, @ahp.TurnState::Error)
      guard chat.turns[0].response_parts[0] is @ahp.ResponsePart::Error(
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
        ],
        models: [],
        current_model_id: None,
        modes: [],
        current_mode_id: None,
      }
      let (option_ids, mode_uses_legacy) = h.bridge.sync_config(
        h.host,
        sess_res,
      )
      assert_false(mode_uses_legacy)
      assert_true(option_ids.contains("mode"))
      assert_false(option_ids.contains("model"))

      let resolved = h.ahp_client.resolve_session_config()
      guard resolved.schema is Object(sc) &&
        sc.get("properties") is Some(Object(props)) &&
        resolved.values is Object(vals) else {
        abort("expected schema.properties and values")
      }
      assert_true(props.contains("mode"))
      guard props.get("mode") is Some(Object(mode_prop)) else {
        abort("expected mode schema object")
      }
      assert_eq(mode_prop.get("sessionMutable"), Some(Json::boolean(true)))
      assert_eq(mode_prop.get("chatMutable"), Some(Json::boolean(true)))
      assert_eq(vals.get("mode"), Some(Json::string("ask")))

      let chat_uri = h.setup_bound_chat(
        "ahp-session:/wb-cfg",
        new_wb_acp_session(
          h.acp_client,
          "acp-cfg-1",
          config_option_ids=option_ids,
          mode_uses_legacy~,
        ),
      )

      let _ = h.ahp_client.dispatch(
        "ahp-session:/wb-cfg",
        @ahp.action_session_config_changed(
          Json::object({
            "mode": Json::string("plan"),
            "sensitiveEditLocations": Json::boolean(true),
          }),
        ),
      )
      assert_eq(synced.get(), "config:mode=plan")
      assert_eq(received_updates, [("mode", "plan")])

      let _ = h.ahp_client.dispatch(
        chat_uri,
        @ahp.action_chat_config_changed(
          Json::object({ "mode": Json::string("ask") }),
        ),
      )
      assert_eq(synced.get(), "config:mode=ask")
      assert_eq(received_updates, [("mode", "plan"), ("mode", "ask")])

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
      let (legacy_ids, is_legacy) = h.bridge.sync_config(h.host, legacy_res)
      assert_true(is_legacy)
      h.bridge.sessions_by_chat[chat_uri] = new_wb_acp_session(
        h.acp_client,
        "acp-legacy",
        config_option_ids=legacy_ids,
        mode_uses_legacy=is_legacy,
      )
      let _ = h.ahp_client.dispatch(
        "ahp-session:/wb-cfg",
        @ahp.action_session_config_changed(
          Json::object({ "mode": Json::string("architect") }),
        ),
      )
      assert_eq(synced.get(), "mode:architect")
      assert_eq(received_modes, ["architect"])
    },
  )
}

///|
async test "ACP config_option_update syncs models, schema, and session/configChanged to clients" {
  with_wb_harness(
    (_meth, _params, _acp_server) => Json::object({}),
    async fn(h) {
      let acp_sess = new_wb_acp_session(h.acp_client, "acp-dyn-cfg")
      let _chat_uri = h.setup_bound_chat("ahp-session:/wb-dyn", acp_sess)

      // 模拟 Agent 在运行期间推送 config_option_update（模型与思考等级变更）
      h.bridge.route_acp_update(@acp.SessionNotification::{
        session_id: "acp-dyn-cfg",
        update: @acp.SessionUpdate::ConfigOptionUpdate([
          @acp.ConfigOption::{
            id: "model",
            name: "Model",
            category: Some("model"),
            kind: "select",
            current_value: "gemini-pro-next",
            options: [
              @acp.ConfigOptionValue::{
                value: "gemini-pro-next",
                name: "Gemini Pro Next",
                description: None,
              },
            ],
          },
          @acp.ConfigOption::{
            id: "thought_level",
            name: "Thinking",
            category: Some("thought_level"),
            kind: "select",
            current_value: "high",
            options: [
              @acp.ConfigOptionValue::{
                value: "low",
                name: "Low",
                description: None,
              },
              @acp.ConfigOptionValue::{
                value: "high",
                name: "High",
                description: None,
              },
            ],
          },
        ]),
      })

      let mut saw_cfg_changed = false
      for ;; {
        let env = h.actions.get()
        if env.channel == "ahp-session:/wb-dyn" &&
          action_kind(env) is Some(("session/configChanged", obj)) &&
          obj.get("config") is Some(Object(cfg)) {
          assert_eq(cfg.get("thought_level"), Some(Json::string("high")))
          saw_cfg_changed = true
          break
        }
      }
      assert_true(saw_cfg_changed)
      assert_eq(acp_sess.current_model_id, Some("gemini-pro-next"))
      assert_true(acp_sess.config_option_ids.contains("thought_level"))

      let resolved = h.ahp_client.resolve_session_config()
      guard resolved.values is Object(vals) else {
        abort("expected resolved config values")
      }
      assert_eq(vals.get("thought_level"), Some(Json::string("high")))
    },
  )
}

///|
test "format_quota_markdown renders weekly and 5-hour limits including disabled buckets" {
  let sample =
    #|{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","description":"Models within this group: Gemini Neon","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.84,"reset_time":"2027-01-03T04:05:40Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.73,"reset_time":"2026-12-29T18:28:07Z"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0,"reset_time":"2027-01-02T07:50:24Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","disabled":true,"remaining_fraction":1}]}]}}}
  let md = format_quota_markdown(sample)
  assert_true(md.contains("### Account Quota"))
  assert_true(md.contains("| Gemini Models | Weekly |"))
  assert_true(md.contains("**84%**"))
  assert_true(md.contains("| Gemini Models | 5-Hour |"))
  assert_true(md.contains("**73%**"))
  assert_true(md.contains("| Claude and GPT models | 5-Hour | *disabled* |"))
}

///|
async test "ACP bridge /context command reports context window without invoking upstream prompt" {
  let prompt_calls : Ref[Int] = Ref(0)
  with_wb_harness(
    (meth, _params, _acp_server) => {
      match meth {
        "session/prompt" => {
          prompt_calls.val += 1
          Json::object({ "stopReason": Json::string("end_turn") })
        }
        _ => @rpc.method_not_found_error(meth)
      }
    },
    async fn(h) {
      let acp_sess = new_wb_acp_session(
        h.acp_client,
        "acp-ctx-1",
        current_model_id="gemini-4-neon",
      )
      acp_sess.context_used = Some(25_000L)
      acp_sess.context_size = Some(1_000_000L)
      acp_sess.total_input_tokens = 30_000L
      acp_sess.total_output_tokens = 1_200L
      acp_sess.usage_updates = 2

      let chat_uri = h.setup_bound_chat("ahp-session:/wb-ctx", acp_sess)
      let mut chat = @ahp.ChatState::from_json(
        h.ahp_client.subscribe(chat_uri).state,
      )

      let _ = h.ahp_client.start_turn(chat_uri, "t-ctx", "/context")
      for ;; {
        let env = h.actions.get()
        if env.channel == chat_uri {
          chat = @ahp.reduce_chat(chat, env.action)
          if chat.turns.length() == 1 {
            break
          }
        }
      }
      assert_eq(prompt_calls.val, 0)
      guard chat.turns[0].response_parts[0] is @ahp.ResponsePart::Markdown(md) else {
        abort("expected markdown response for /context")
      }
      assert_true(md.content.contains("gemini-4-neon"))
      assert_true(md.content.contains("25,000"))
      assert_true(md.content.contains("1,000,000"))
      assert_true(md.content.contains("2.5%"))
    },
  )
}
