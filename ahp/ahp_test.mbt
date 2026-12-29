///|
/// 辅助断言：验证 `negotiate_protocol_version(offered)` 返回期望结果。
fn assert_negotiated(offered : Array[String], expected : String?) -> Unit raise {
  let actual = @ahp.negotiate_protocol_version(offered)
  assert_eq(actual, expected)
}

///|
/// 辅助断言：验证包含非法版本字符串时抛出 `InvalidProtocolVersion`。
fn assert_invalid_version(offered : Array[String]) -> Unit raise {
  let failed : Bool = try {
    let _ = @ahp.negotiate_protocol_version(offered)
    false
  } catch {
    @ahp.InvalidProtocolVersion(_) => true
  }
  assert_true(failed)
}

///|
test "negotiate_protocol_version matches official compatibility corpus" {
  // 对照 .x/agent-host-protocol/types/test-cases/version-negotiation.json 全部 13 条合法用例
  assert_negotiated([], None)
  assert_negotiated(["0.9.0"], Some("0.9.0"))
  assert_negotiated(["1.0.0"], Some("1.0.0"))
  assert_negotiated(["0.9.0", "1.0.0"], Some("1.0.0"))
  assert_negotiated(["1.0.0", "0.9.0"], Some("1.0.0"))
  assert_negotiated(["1.1.0", "1.0.0", "0.9.0"], Some("1.1.0"))
  assert_negotiated(["1.2.0", "1.1.0", "1.0.0", "0.9.0"], Some("1.2.0"))
  assert_negotiated(["0.9.8", "0.9.10"], Some("0.9.10"))
  assert_negotiated(["1.1.0", "1.10.0", "1.2.99"], Some("1.10.0"))
  assert_negotiated(["1.2.99", "1.10.0", "1.1.0"], Some("1.10.0"))
  assert_negotiated(["2.0.0", "0.10.0", "0.8.99"], None)
  assert_negotiated(["2.0.0", "0.10.0", "0.9.1"], Some("0.9.1"))
  assert_negotiated(["1.0.0", "1.0.0"], Some("1.0.0"))
}

///|
test "negotiate_protocol_version rejects malformed SemVer strings" {
  // 对照 .x/agent-host-protocol/types/test-cases/version-negotiation.json 全部 11 条非法用例
  assert_invalid_version(["1.0"])
  assert_invalid_version(["1.0.0.0"])
  assert_invalid_version(["01.0.0"])
  assert_invalid_version(["1.00.0"])
  assert_invalid_version(["1.0.01"])
  assert_invalid_version(["1.0.0-beta"])
  assert_invalid_version(["1.0.0+build"])
  assert_invalid_version([" 1.0.0"])
  assert_invalid_version(["1.0.0\n"])
  assert_invalid_version(["1.-1.0"])
  assert_invalid_version(["1.0.0", "invalid"])
}

///|
test "RootState, Snapshot, and InitializeResult serialize to AHP 1.2.0 wire JSON" {
  let root = @ahp.RootState::{
    agents: [
      @ahp.AgentInfo::{
        provider: "antigravity",
        display_name: "Antigravity (Mock)",
        description: "Mock host",
        models: [
          @ahp.SessionModelInfo::{
            id: "mock-default",
            provider: "antigravity",
            name: "Default",
            max_context_window: None,
          },
        ],
      },
    ],
    active_sessions: 0,
  }
  let snap = @ahp.Snapshot::{
    resource: @ahp.root_channel,
    state: root.to_json(),
    from_seq: 0,
  }
  let init_res = @ahp.InitializeResult::{
    protocol_version: @ahp.protocol_version,
    server_seq: 0,
    server_info: @ahp.ServerInfo::{ name: "agy-ahp", version: "0.1.0" },
    snapshots: [snap],
    default_directory: Some("file:///tmp"),
    path_style: Some("posix"),
  }

  let expected = Json::object({
    "protocolVersion": Json::string("1.2.0"),
    "serverSeq": Json::number(0.0),
    "serverInfo": Json::object({
      "name": Json::string("agy-ahp"),
      "version": Json::string("0.1.0"),
    }),
    "snapshots": Json::array([
      Json::object({
        "resource": Json::string("ahp-root://"),
        "state": Json::object({
          "agents": Json::array([
            Json::object({
              "provider": Json::string("antigravity"),
              "displayName": Json::string("Antigravity (Mock)"),
              "description": Json::string("Mock host"),
              "models": Json::array([
                Json::object({
                  "id": Json::string("mock-default"),
                  "provider": Json::string("antigravity"),
                  "name": Json::string("Default"),
                }),
              ]),
              "protectedResources": Json::array([]),
            }),
          ]),
          "activeSessions": Json::number(0.0),
        }),
        "fromSeq": Json::number(0.0),
      }),
    ]),
    "defaultDirectory": Json::string("file:///tmp"),
    "environment": Json::object({ "pathStyle": Json::string("posix") }),
  })
  assert_eq(init_res.to_json(), expected)
}

///|
test "format_iso8601_utc formats epoch, leap day, and regular timestamps" {
  assert_eq(@ahp.format_iso8601_utc(0L), "1970-01-01T00:00:00.000Z")
  // 2024-02-29T23:59:59.456Z = 1709251199456 ms
  assert_eq(@ahp.format_iso8601_utc(1709251199456L), "2024-02-29T23:59:59.456Z")
  // 2026-12-27T12:30:05.007Z = 1798374605007 ms
  assert_eq(@ahp.format_iso8601_utc(1798374605007L), "2026-12-27T12:30:05.007Z")
}

///|
test "SessionStatus bitmask helpers preserve IsRead and IsArchived flags" {
  let read_idle = @ahp.with_status_flag(
    @ahp.status_idle,
    @ahp.status_is_read,
    true,
  )
  assert_eq(read_idle, 33)

  let read_in_progress = @ahp.with_activity_status(
    read_idle,
    @ahp.status_in_progress,
  )
  assert_eq(read_in_progress, 40)

  let unread_in_progress = @ahp.with_status_flag(
    read_in_progress,
    @ahp.status_is_read,
    false,
  )
  assert_eq(unread_in_progress, 8)
}

///|
test "ChatState and ActionEnvelope serialize to AHP wire JSON" {
  let part = @ahp.MarkdownPart::{ id: "p1", content: "hello" }
  let active = @ahp.ActiveTurn::{
    id: "t1",
    started_at: "2026-12-27T12:00:00.000Z",
    message: Json::object({
      "text": Json::string("hi"),
      "origin": Json::object({ "kind": Json::string("user") }),
    }),
    response_parts: [@ahp.ResponsePart::Markdown(part)],
    usage: None,
  }
  let chat = @ahp.ChatState::{
    resource: "ahp-chat:/c1",
    title: "Chat",
    status: @ahp.status_in_progress,
    modified_at: "2026-12-27T12:00:00.000Z",
    working_directories: None,
    turns: [],
    active_turn: Some(active),
    config_values: None,
  }
  guard chat.to_json() is Object(chat_obj) else { abort("expected object") }
  assert_eq(chat_obj.get("resource"), Some(Json::string("ahp-chat:/c1")))
  assert_eq(chat_obj.get("status"), Some(Json::number(8.0)))
  assert_true(chat_obj.get("activeTurn") is Some(Object(_)))

  let env = @ahp.ActionEnvelope::{
    channel: "ahp-chat:/c1",
    action: @ahp.action_chat_delta("t1", "p1", " world"),
    server_seq: 3,
    origin: Some(@ahp.ActionOrigin::{ client_id: "client-1", client_seq: 2 }),
    rejection_reason: None,
  }
  assert_eq(
    env.to_json(),
    Json::object({
      "channel": Json::string("ahp-chat:/c1"),
      "action": Json::object({
        "type": Json::string("chat/delta"),
        "turnId": Json::string("t1"),
        "partId": Json::string("p1"),
        "content": Json::string(" world"),
      }),
      "serverSeq": Json::number(3.0),
      "origin": Json::object({
        "clientId": Json::string("client-1"),
        "clientSeq": Json::number(2.0),
      }),
    }),
  )
}

///|
test "AHP core wire types round-trip through to_json and from_json" {
  let root = @ahp.RootState::{
    agents: [
      @ahp.AgentInfo::{
        provider: "antigravity",
        display_name: "Antigravity",
        description: "ACP bridge",
        models: [
          @ahp.SessionModelInfo::{
            id: "gemini-4-neon",
            provider: "antigravity",
            name: "Gemini Neon",
            max_context_window: Some(1_000_000L),
          },
        ],
      },
    ],
    active_sessions: 1,
  }
  assert_eq(@ahp.RootState::from_json(root.to_json()), root)

  let init_res = @ahp.InitializeResult::{
    protocol_version: "1.2.0",
    server_seq: 42L,
    server_info: @ahp.ServerInfo::{ name: "agy-ahp", version: "0.1.0" },
    snapshots: [
      @ahp.Snapshot::{
        resource: @ahp.root_channel,
        state: root.to_json(),
        from_seq: 42L,
      },
    ],
    default_directory: Some("file:///workspace"),
    path_style: Some("posix"),
  }
  assert_eq(@ahp.InitializeResult::from_json(init_res.to_json()), init_res)

  let chat_summary = @ahp.ChatSummary::{
    resource: "ahp-chat:/c1",
    title: "Fix bug",
    status: @ahp.status_idle,
    modified_at: "2026-12-28T00:00:00.000Z",
    working_directories: Some(["file:///workspace"]),
  }
  let sess_state = @ahp.SessionState::{
    provider: "antigravity",
    title: "Fix bug",
    status: @ahp.status_idle,
    lifecycle: @ahp.SessionLifecycle::Ready,
    active_clients: [],
    chats: [chat_summary],
    default_chat: "ahp-chat:/c1",
    working_directories: Some(["file:///workspace"]),
    config_schema: Json::object({ "type": Json::string("object") }),
    config_values: Json::object({ "mode": Json::string("plan") }),
  }
  assert_eq(@ahp.SessionState::from_json(sess_state.to_json()), sess_state)

  let summary = @ahp.SessionSummary::{
    resource: "ahp-session:/s1",
    provider: "antigravity",
    title: "Fix bug",
    status: @ahp.status_idle,
    created_at: "2026-12-28T00:00:00.000Z",
    modified_at: "2026-12-28T00:01:00.000Z",
    working_directories: Some(["file:///workspace"]),
    chats: [chat_summary],
    default_chat: "ahp-chat:/c1",
  }
  assert_eq(@ahp.SessionSummary::from_json(summary.to_json()), summary)
}

///|
test "ChatState, ToolCallPart, ActionEnvelope, and Resource types round-trip" {
  let tc = @ahp.ToolCallPart::{
    tool_call_id: "tc-1",
    tool_name: "read_file",
    display_name: "Read README.md",
    status: "completed",
    invocation_message: "Read README.md",
    tool_input: Some("{\"path\":\"README.md\"}"),
    confirmed: Some("not-needed"),
    options: None,
    success: Some(true),
    past_tense_message: Some("Read README.md"),
    content: Some([
      Json::object({
        "type": Json::string("text"),
        "text": Json::string("# agy-ahp"),
      }),
    ]),
    cancellation_reason: None,
  }
  let turn = @ahp.CompletedTurn::{
    id: "t1",
    started_at: "2026-12-28T00:00:00.000Z",
    duration: 250L,
    message: Json::object({ "text": Json::string("hi") }),
    response_parts: [
      @ahp.ResponsePart::Reasoning(@ahp.ReasoningPart::{
        id: "r1",
        content: "thinking",
      }),
      @ahp.ResponsePart::ToolCall(tc),
      @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{
        id: "m1",
        content: "done",
      }),
    ],
    usage: Some(Json::object({ "inputTokens": Json::number(10.0) })),
    state: @ahp.TurnState::Complete,
  }
  let chat = @ahp.ChatState::{
    resource: "ahp-chat:/c1",
    title: "Chat",
    status: @ahp.status_idle,
    modified_at: "2026-12-28T00:01:00.000Z",
    working_directories: None,
    turns: [turn],
    active_turn: None,
    config_values: Some(
      Json::object({ "thought_level": Json::string("high") }),
    ),
  }
  assert_eq(@ahp.ChatState::from_json(chat.to_json()), chat)

  let env = @ahp.ActionEnvelope::{
    channel: "ahp-chat:/c1",
    action: @ahp.action_chat_turn_started(
      "t2",
      "2026-12-28T00:02:00.000Z",
      "hello",
      model_id="gemini-4-neon",
      provider="antigravity",
    ),
    server_seq: 9L,
    origin: Some(@ahp.ActionOrigin::{ client_id: "c1", client_seq: 4L }),
    rejection_reason: None,
  }
  assert_eq(@ahp.ActionEnvelope::from_json(env.to_json()), env)

  let meta = @ahp.ResourceMetadata::{
    uri: "file:///workspace/README.md",
    resource_type: "file",
    size: Some(1024L),
    mtime: Some("2026-12-28T00:00:00.000Z"),
    ctime: None,
  }
  assert_eq(@ahp.ResourceMetadata::from_json(meta.to_json()), meta)

  let entry = @ahp.DirectoryEntry::{ name: "ahp", entry_type: "directory" }
  assert_eq(@ahp.DirectoryEntry::from_json(entry.to_json()), entry)

  let content = @ahp.ResourceContent::{
    data: "hello",
    encoding: "utf-8",
    content_type: "text/plain",
  }
  assert_eq(@ahp.ResourceContent::from_json(content.to_json()), content)

  assert_true(@ahp.is_client_dispatchable("chat/turnStarted"))
  assert_true(@ahp.is_client_dispatchable("chat/toolCallConfirmed"))
  assert_false(@ahp.is_client_dispatchable("chat/delta"))
}
