///|
fn sample_chat_state() -> @ahp.ChatState {
  @ahp.ChatState::{
    resource: "ahp-chat:/c-test",
    title: "Chat",
    status: @ahp.status_idle,
    modified_at: "2026-12-27T12:00:00.000Z",
    working_directories: None,
    turns: [],
    active_turn: None,
    config_values: None,
  }
}

///|
fn turn_started_action(turn_id : String, text : String) -> Json {
  Json::object({
    "type": Json::string("chat/turnStarted"),
    "turnId": Json::string(turn_id),
    "startedAt": Json::string("2026-12-27T12:01:00.000Z"),
    "message": Json::object({
      "text": Json::string(text),
      "origin": Json::object({ "kind": Json::string("user") }),
    }),
  })
}

///|
test "reduce_root updates agents and activeSessions without mutating input" {
  let s0 = @ahp.RootState::{ agents: [], active_sessions: 0, }
  let agent = @ahp.AgentInfo::{
    provider: "antigravity",
    display_name: "Antigravity",
    description: "ACP",
    models: [
      @ahp.SessionModelInfo::{
        id: "gemini-4-neon",
        provider: "antigravity",
        name: "Gemini Neon",
        max_context_window: Some(1_000_000L),
      },
    ],
  }
  let s1 = @ahp.reduce_root(s0, @ahp.action_root_agents_changed([agent]))
  assert_eq(s0.agents.length(), 0)
  assert_eq(s1.agents, [agent])

  let s2 = @ahp.reduce_root(s1, @ahp.action_root_active_sessions_changed(3))
  assert_eq(s1.active_sessions, 0)
  assert_eq(s2.active_sessions, 3)
}

///|
test "reduce_session handles ready, title, read/archived flags, and chatUpdated" {
  let chat_summary = @ahp.ChatSummary::{
    resource: "ahp-chat:/c1",
    title: "Chat",
    status: @ahp.status_idle,
    modified_at: "2026-12-27T12:00:00.000Z",
    working_directories: None,
  }
  let s0 = @ahp.SessionState::{
    provider: "antigravity",
    title: "Antigravity",
    status: @ahp.status_idle,
    lifecycle: @ahp.SessionLifecycle::Creating,
    active_clients: [],
    chats: [chat_summary],
    default_chat: "ahp-chat:/c1",
    working_directories: None,
    config_schema: Json::object({
      "type": Json::string("object"),
      "properties": Json::object({}),
    }),
    config_values: Json::object({}),
  }

  let s1 = @ahp.reduce_session(
    s0,
    Json::object({ "type": Json::string("session/ready") }),
  )
  assert_eq(s1.lifecycle, @ahp.SessionLifecycle::Ready)

  let s2 = @ahp.reduce_session(s1, @ahp.action_session_title_changed("Fix bug"))
  assert_eq(s2.title, "Fix bug")

  let s3 = @ahp.reduce_session(
    s2,
    Json::object({
      "type": Json::string("session/isReadChanged"),
      "isRead": Json::boolean(true),
    }),
  )
  assert_eq(s3.status, @ahp.status_idle | @ahp.status_is_read)

  let s4 = @ahp.reduce_session(
    s3,
    @ahp.action_session_chat_updated(
      "ahp-chat:/c1",
      Json::object({
        "title": Json::string("Updated"),
        "status": Json::number(8.0),
      }),
    ),
  )
  assert_eq(s4.chats[0].title, "Updated")
  assert_eq(s4.chats[0].status, @ahp.status_in_progress)

  let s5 = @ahp.reduce_session(
    s4,
    Json::object({
      "type": Json::string("session/configChanged"),
      "config": Json::object({ "mode": Json::string("plan") }),
    }),
  )
  assert_eq(s5.config_values, Json::object({ "mode": Json::string("plan") }))
}

///|
test "reduce_chat streams reasoning, markdown, usage, and completes turn" {
  let s0 = sample_chat_state()
  let s1 = @ahp.reduce_chat(s0, turn_started_action("t1", "explain"))
  assert_eq(s1.status, @ahp.status_in_progress)
  assert_true(s1.active_turn is Some(_))

  let s2 = @ahp.reduce_chat(
    s1,
    @ahp.action_chat_response_part(
      "t1",
      @ahp.ResponsePart::Reasoning(@ahp.ReasoningPart::{
        id: "r1",
        content: "",
      }),
    ),
  )
  let s3 = @ahp.reduce_chat(
    s2,
    @ahp.action_chat_reasoning("t1", "r1", "step 1"),
  )
  let s4 = @ahp.reduce_chat(
    s3,
    @ahp.action_chat_response_part(
      "t1",
      @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{ id: "m1", content: "", }),
    ),
  )
  let s5 = @ahp.reduce_chat(s4, @ahp.action_chat_delta("t1", "m1", "Hello "))
  let s6 = @ahp.reduce_chat(s5, @ahp.action_chat_delta("t1", "m1", "World"))
  let s7 = @ahp.reduce_chat(
    s6,
    @ahp.action_chat_usage("t1", input_tokens=100L, output_tokens=20L),
  )
  let s8 = @ahp.reduce_chat(s7, @ahp.action_chat_turn_complete("t1", 450L))

  assert_eq(s8.status, @ahp.status_idle)
  assert_eq(s8.active_turn, None)
  assert_eq(s8.turns.length(), 1)
  assert_eq(s8.turns[0].state, @ahp.TurnState::Complete)
  assert_eq(s8.turns[0].duration, 450L)
  assert_true(s8.turns[0].usage is Some(_))
  assert_eq(s8.turns[0].response_parts.length(), 2)
  assert_eq(
    s8.turns[0].response_parts[0],
    @ahp.ResponsePart::Reasoning(@ahp.ReasoningPart::{
      id: "r1",
      content: "step 1",
    }),
  )
  assert_eq(
    s8.turns[0].response_parts[1],
    @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{
      id: "m1",
      content: "Hello World",
    }),
  )
}

///|
test "reduce_chat tracks tool call approval lifecycle and InputNeeded status" {
  let s0 = @ahp.reduce_chat(
    sample_chat_state(),
    turn_started_action("t1", "ls"),
  )
  let s1 = @ahp.reduce_chat(
    s0,
    @ahp.action_chat_tool_call_start("t1", "tc1", "run_command", "ls -la"),
  )
  assert_eq(s1.status, @ahp.status_in_progress)

  // 无 confirmed 字段进入 pending-confirmation，Chat 状态变为 InputNeeded (24)
  let s2 = @ahp.reduce_chat(
    s1,
    @ahp.action_chat_tool_call_ready(
      "t1",
      "tc1",
      "ls -la",
      tool_input="{\"cmd\":\"ls\"}",
      options=[
        Json::object({
          "id": Json::string("allow"),
          "label": Json::string("Allow"),
          "kind": Json::string("approve"),
        }),
      ],
    ),
  )
  assert_eq(s2.status, @ahp.status_input_needed)

  // 用户批准后回到 running，Chat 状态恢复 InProgress (8)
  let s3 = @ahp.reduce_chat(
    s2,
    Json::object({
      "type": Json::string("chat/toolCallConfirmed"),
      "turnId": Json::string("t1"),
      "toolCallId": Json::string("tc1"),
      "approved": Json::boolean(true),
      "confirmed": Json::string("user-action"),
    }),
  )
  assert_eq(s3.status, @ahp.status_in_progress)

  // 工具完成后进入 completed，并在最终快照里保留完整工具结果
  let s4 = @ahp.reduce_chat(
    s3,
    @ahp.action_chat_tool_call_complete(
      "t1",
      "tc1",
      true,
      "ls -la",
      output_text="README.md",
    ),
  )
  let s5 = @ahp.reduce_chat(s4, @ahp.action_chat_turn_complete("t1", 120L))
  assert_eq(s5.turns.length(), 1)
  guard s5.turns[0].response_parts[0] is @ahp.ResponsePart::ToolCall(tc) else {
    abort("expected ToolCall part in completed turn")
  }
  assert_eq(tc.status, "completed")
  assert_eq(tc.success, Some(true))
  assert_eq(tc.confirmed, Some("user-action"))
}

///|
test "reduce_chat cancels non-terminal tool calls when turn is cancelled" {
  let s0 = @ahp.reduce_chat(
    sample_chat_state(),
    turn_started_action("t1", "hi"),
  )
  let s1 = @ahp.reduce_chat(
    s0,
    @ahp.action_chat_tool_call_start("t1", "tc1", "run_command", "sleep 10"),
  )
  let s2 = @ahp.reduce_chat(s1, @ahp.action_chat_turn_cancelled("t1", 50L))
  assert_eq(s2.status, @ahp.status_idle)
  assert_eq(s2.turns.length(), 1)
  assert_eq(s2.turns[0].state, @ahp.TurnState::Cancelled)
  guard s2.turns[0].response_parts[0] is @ahp.ResponsePart::ToolCall(tc) else {
    abort("expected ToolCall part")
  }
  assert_eq(tc.status, "cancelled")
  assert_eq(tc.cancellation_reason, Some("skipped"))
}

///|
test "reduce_chat appends error part and sets Error status on chat/error" {
  let s0 = @ahp.reduce_chat(
    sample_chat_state(),
    turn_started_action("t1", "hi"),
  )
  let s1 = @ahp.reduce_chat(
    s0,
    @ahp.action_chat_error("t1", 90L, "acp_error", "process exited"),
  )
  assert_eq(s1.status, @ahp.status_error)
  assert_eq(s1.active_turn, None)
  assert_eq(s1.turns.length(), 1)
  assert_eq(s1.turns[0].state, @ahp.TurnState::Error)
  assert_eq(s1.turns[0].response_parts.length(), 1)
  assert_true(s1.turns[0].response_parts[0] is @ahp.ResponsePart::Error(_))
}

///|
test "reduce_chat ignores mismatched turnId and handles denied tool calls" {
  let s0 = @ahp.reduce_chat(
    sample_chat_state(),
    turn_started_action("t1", "hi"),
  )
  let ignored = @ahp.reduce_chat(
    s0,
    @ahp.action_chat_delta("wrong-turn", "p1", "nope"),
  )
  assert_eq(ignored, s0)

  let s1 = @ahp.reduce_chat(
    s0,
    @ahp.action_chat_tool_call_start("t1", "tc1", "rm", "rm file"),
  )
  let s2 = @ahp.reduce_chat(
    s1,
    @ahp.action_chat_tool_call_ready("t1", "tc1", "rm file"),
  )
  let s3 = @ahp.reduce_chat(
    s2,
    Json::object({
      "type": Json::string("chat/toolCallConfirmed"),
      "turnId": Json::string("t1"),
      "toolCallId": Json::string("tc1"),
      "approved": Json::boolean(false),
      "reason": Json::string("denied"),
    }),
  )
  assert_eq(s3.status, @ahp.status_in_progress)
  guard s3.active_turn is Some(active) &&
    active.response_parts[0] is @ahp.ResponsePart::ToolCall(tc) else {
    abort("expected denied tool call")
  }
  assert_eq(tc.status, "cancelled")
  assert_eq(tc.cancellation_reason, Some("denied"))
}

///|
test "reduce_chat chat/isReadChanged preserves InProgress activity bit" {
  let s0 = @ahp.reduce_chat(
    sample_chat_state(),
    turn_started_action("t1", "hi"),
  )
  let s1 = @ahp.reduce_chat(
    s0,
    Json::object({
      "type": Json::string("chat/isReadChanged"),
      "isRead": Json::boolean(true),
    }),
  )
  assert_eq(s1.status, @ahp.status_in_progress | @ahp.status_is_read)
}

///|
test "reduce_chat chat/configChanged merges and replaces config values" {
  assert_true(@ahp.is_client_dispatchable("chat/configChanged"))
  let s1 = @ahp.reduce_chat(
    sample_chat_state(),
    @ahp.action_chat_config_changed(
      Json::object({
        "mode": Json::string("chat"),
        "thought_level": Json::string("high"),
      }),
    ),
  )
  let s2 = @ahp.reduce_chat(
    s1,
    @ahp.action_chat_config_changed(
      Json::object({ "thought_level": Json::string("low") }),
    ),
  )
  assert_eq(
    s2.config_values,
    Some(
      Json::object({
        "mode": Json::string("chat"),
        "thought_level": Json::string("low"),
      }),
    ),
  )
  let s3 = @ahp.reduce_chat(
    s2,
    @ahp.action_chat_config_changed(
      Json::object({ "thought_level": Json::string("medium") }),
      replace=true,
    ),
  )
  assert_eq(
    s3.config_values,
    Some(Json::object({ "thought_level": Json::string("medium") })),
  )
}

///|
test "reduce_session upserts multiple activeClients by clientId and removes single client" {
  assert_true(@ahp.is_client_dispatchable("session/activeClientRemoved"))
  let s0 = @ahp.SessionState::{
    provider: "antigravity",
    title: "Antigravity",
    status: @ahp.status_idle,
    lifecycle: @ahp.SessionLifecycle::Ready,
    active_clients: [],
    chats: [],
    default_chat: "ahp-chat:/c1",
    working_directories: None,
    config_schema: Json::object({
      "type": Json::string("object"),
      "properties": Json::object({}),
    }),
    config_values: Json::object({}),
  }
  let c1_v1 = Json::object({
    "clientId": Json::string("w1"),
    "tools": Json::array([]),
  })
  let c2 = Json::object({
    "clientId": Json::string("w2"),
    "tools": Json::array([]),
  })
  let c1_v2 = Json::object({
    "clientId": Json::string("w1"),
    "tools": Json::array([Json::string("search")]),
  })

  let s1 = @ahp.reduce_session(s0, @ahp.action_session_active_client_set(c1_v1))
  let s2 = @ahp.reduce_session(s1, @ahp.action_session_active_client_set(c2))
  assert_eq(s2.active_clients.length(), 2)
  assert_eq(s2.active_clients, [c1_v1, c2])

  // 更新 w1 时原地替换，不能擦除 w2
  let s3 = @ahp.reduce_session(s2, @ahp.action_session_active_client_set(c1_v2))
  assert_eq(s3.active_clients, [c1_v2, c2])

  // 移除 w1 时仅删除 w1，保留 w2
  let s4 = @ahp.reduce_session(
    s3,
    @ahp.action_session_active_client_removed("w1"),
  )
  assert_eq(s4.active_clients, [c2])
  assert_eq(s2.active_clients.length(), 2)
}

///|
test "reduce_chat handles chat/truncated and chat/isArchivedChanged" {
  assert_true(@ahp.is_client_dispatchable("chat/truncated"))
  assert_true(@ahp.is_client_dispatchable("chat/isArchivedChanged"))

  let s0 = sample_chat_state()
  let s1 = @ahp.reduce_chat(s0, turn_started_action("t1", "first"))
  let s2 = @ahp.reduce_chat(s1, @ahp.action_chat_turn_complete("t1", 10L))
  let s3 = @ahp.reduce_chat(s2, turn_started_action("t2", "second"))
  let s4 = @ahp.reduce_chat(s3, @ahp.action_chat_turn_complete("t2", 20L))
  assert_eq(s4.turns.length(), 2)

  // 归档标志保留活动状态位
  let archived = @ahp.reduce_chat(
    s3,
    @ahp.action_chat_is_archived_changed(true),
  )
  assert_eq(archived.status, @ahp.status_in_progress | @ahp.status_is_archived)

  // 未知 turnId 保持原状
  let unchanged = @ahp.reduce_chat(
    s4,
    @ahp.action_chat_truncated(turn_id="no-such-turn"),
  )
  assert_eq(unchanged.turns.length(), 2)

  // 截断至 t1 保留 t1 并丢弃 t2
  let after_t1 = @ahp.reduce_chat(s4, @ahp.action_chat_truncated(turn_id="t1"))
  assert_eq(after_t1.turns.length(), 1)
  assert_eq(after_t1.turns[0].id, "t1")
  assert_eq(after_t1.active_turn, None)
  assert_eq(after_t1.status, @ahp.status_idle)

  // 省略 turnId 清空全部历史
  let cleared = @ahp.reduce_chat(s4, @ahp.action_chat_truncated())
  assert_eq(cleared.turns.length(), 0)
  assert_eq(cleared.active_turn, None)
}
