///|
/// 纯函数 AHP 状态机 Reducer（对照 `.x/agent-host-protocol/types/` 中
/// `channels-root/reducer.ts`、`channels-session/reducer.ts` 与 `channels-chat/reducer.ts`）。
///
/// 所有 reducer 均无副作用、不修改入参状态对象，保证「实时广播的 action 流」与
/// 「断线重连/重新订阅拉取的 Snapshot」在任意时刻完全等价。

///|
fn json_str(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn json_int(obj : Map[String, Json], key : String) -> Int? {
  match obj.get(key) {
    Some(Number(n, ..)) => Some(n.to_int())
    _ => None
  }
}

///|
fn json_int64(obj : Map[String, Json], key : String) -> Int64? {
  match obj.get(key) {
    Some(Number(n, ..)) => Some(n.to_int64())
    _ => None
  }
}

///|
fn json_bool(obj : Map[String, Json], key : String) -> Bool? {
  match obj.get(key) {
    Some(True) => Some(true)
    Some(False) => Some(false)
    _ => None
  }
}

///|
fn parse_agent_list(json : Json?) -> Array[AgentInfo]? {
  guard json is Some(Array(items)) else { return None }
  let out : Array[AgentInfo] = []
  for item in items {
    guard item is Object(obj) else { continue }
    guard json_str(obj, "provider") is Some(provider) else { continue }
    let display_name = json_str(obj, "displayName").unwrap_or(provider)
    let description = json_str(obj, "description").unwrap_or("")
    let models : Array[SessionModelInfo] = []
    if obj.get("models") is Some(Array(m_items)) {
      for m in m_items {
        guard m is Object(m_obj) else { continue }
        guard json_str(m_obj, "id") is Some(id) else { continue }
        models.push(SessionModelInfo::{
          id,
          provider: json_str(m_obj, "provider").unwrap_or(provider),
          name: json_str(m_obj, "name").unwrap_or(id),
        })
      }
    }
    out.push(AgentInfo::{ provider, display_name, description, models })
  }
  Some(out)
}

///|
/// 根频道纯 Reducer（`ahp-root://`）。
pub fn reduce_root(state : RootState, action : Json) -> RootState {
  guard action is Object(obj) else { return state }
  guard json_str(obj, "type") is Some(kind) else { return state }
  match kind {
    "root/agentsChanged" =>
      match parse_agent_list(obj.get("agents")) {
        Some(agents) =>
          RootState::{ agents, active_sessions: state.active_sessions }
        None => state
      }
    "root/activeSessionsChanged" =>
      match json_int(obj, "activeSessions") {
        Some(active_sessions) =>
          RootState::{ agents: state.agents.copy(), active_sessions }
        None => state
      }
    _ => state
  }
}

///|
/// 会话频道纯 Reducer（`ahp-session:`）。
pub fn reduce_session(state : SessionState, action : Json) -> SessionState {
  guard action is Object(obj) else { return state }
  guard json_str(obj, "type") is Some(kind) else { return state }
  match kind {
    "session/ready" =>
      SessionState::{
        ..state,
        active_clients: state.active_clients.copy(),
        chats: state.chats.copy(),
        lifecycle: SessionLifecycle::Ready,
      }
    "session/creationFailed" =>
      SessionState::{
        ..state,
        active_clients: state.active_clients.copy(),
        chats: state.chats.copy(),
        lifecycle: SessionLifecycle::Failed,
      }
    "session/titleChanged" =>
      match json_str(obj, "title") {
        Some(title) =>
          SessionState::{
            ..state,
            active_clients: state.active_clients.copy(),
            chats: state.chats.copy(),
            title,
          }
        None => state
      }
    "session/isReadChanged" =>
      match json_bool(obj, "isRead") {
        Some(is_read) =>
          SessionState::{
            ..state,
            active_clients: state.active_clients.copy(),
            chats: state.chats.copy(),
            status: with_status_flag(state.status, status_is_read, is_read),
          }
        None => state
      }
    "session/isArchivedChanged" =>
      match json_bool(obj, "isArchived") {
        Some(is_archived) =>
          SessionState::{
            ..state,
            active_clients: state.active_clients.copy(),
            chats: state.chats.copy(),
            status: with_status_flag(
              state.status,
              status_is_archived,
              is_archived,
            ),
          }
        None => state
      }
    "session/activeClientSet" =>
      match obj.get("activeClient") {
        Some(Object(_) as active_client) =>
          SessionState::{
            ..state,
            active_clients: [active_client],
            chats: state.chats.copy(),
          }
        _ => state
      }
    "session/configChanged" =>
      match obj.get("config") {
        Some(Object(patch)) => {
          let merged : Map[String, Json] = Map([])
          if state.config_values is Object(existing) {
            for k, v in existing {
              merged[k] = v
            }
          }
          for k, v in patch {
            merged[k] = v
          }
          SessionState::{
            ..state,
            active_clients: state.active_clients.copy(),
            chats: state.chats.copy(),
            config_values: Json::object(merged),
          }
        }
        _ => state
      }
    "session/chatUpdated" => {
      guard json_str(obj, "chat") is Some(chat_uri) else { return state }
      guard obj.get("changes") is Some(Object(changes)) else { return state }
      let next_chats : Array[ChatSummary] = state.chats.map(c => {
        if c.resource != chat_uri {
          c
        } else {
          ChatSummary::{
            resource: c.resource,
            title: json_str(changes, "title").unwrap_or(c.title),
            status: json_int(changes, "status").unwrap_or(c.status),
            modified_at: json_str(changes, "modifiedAt").unwrap_or(
              c.modified_at,
            ),
            working_directories: c.working_directories,
          }
        }
      })
      SessionState::{
        ..state,
        active_clients: state.active_clients.copy(),
        chats: next_chats,
      }
    }
    _ => state
  }
}

///|
fn has_blocking_tool_call(parts : Array[ResponsePart]) -> Bool {
  for part in parts {
    if part is ResponsePart::ToolCall(tc) && tc.status == "pending-confirmation" {
      return true
    }
  }
  false
}

///|
fn derive_chat_status(
  current_status : Int,
  active_turn : ActiveTurn?,
  terminal_error : Bool,
) -> Int {
  let activity = if terminal_error {
    status_error
  } else {
    match active_turn {
      Some(active) =>
        if has_blocking_tool_call(active.response_parts) {
          status_input_needed
        } else {
          status_in_progress
        }
      None => status_idle
    }
  }
  with_activity_status(current_status, activity)
}

///|
fn parse_response_part(json : Json) -> ResponsePart? {
  guard json is Object(obj) else { return None }
  match json_str(obj, "kind") {
    Some("markdown") =>
      match json_str(obj, "id") {
        Some(id) =>
          Some(
            ResponsePart::Markdown(MarkdownPart::{
              id,
              content: json_str(obj, "content").unwrap_or(""),
            }),
          )
        None => None
      }
    Some("reasoning") =>
      match json_str(obj, "id") {
        Some(id) =>
          Some(
            ResponsePart::Reasoning(ReasoningPart::{
              id,
              content: json_str(obj, "content").unwrap_or(""),
            }),
          )
        None => None
      }
    _ => None
  }
}

///|
fn update_tool_call_in_parts(
  parts : Array[ResponsePart],
  tool_call_id : String,
  updater : (ToolCallPart) -> ToolCallPart,
) -> (Array[ResponsePart], Bool) {
  let next : Array[ResponsePart] = []
  let mut found = false
  for part in parts {
    match part {
      ResponsePart::ToolCall(tc) if tc.tool_call_id == tool_call_id => {
        found = true
        next.push(ResponsePart::ToolCall(updater(tc)))
      }
      other => next.push(other)
    }
  }
  (next, found)
}

///|
fn finalize_chat_turn(
  state : ChatState,
  turn_id : String,
  turn_state : TurnState,
  duration : Int64,
  error_part : Json?,
) -> ChatState {
  guard state.active_turn is Some(active) && active.id == turn_id else {
    return state
  }
  let final_parts : Array[ResponsePart] = active.response_parts.map(part => {
    match part {
      ResponsePart::ToolCall(tc) if tc.status != "completed" &&
        tc.status != "cancelled" =>
        ResponsePart::ToolCall(ToolCallPart::{
          ..tc,
          status: "cancelled",
          options: None,
          cancellation_reason: Some("skipped"),
        })
      other => other
    }
  })
  if error_part is Some(err) {
    final_parts.push(ResponsePart::Error(err))
  }

  let clamped_duration = if duration < 0L { 0L } else { duration }
  let completed = CompletedTurn::{
    id: active.id,
    started_at: active.started_at,
    duration: clamped_duration,
    message: active.message,
    response_parts: final_parts,
    usage: active.usage,
    state: turn_state,
  }
  let next_turns = state.turns.copy()
  next_turns.push(completed)
  let next_status = derive_chat_status(
    state.status,
    None,
    turn_state == TurnState::Error,
  )
  ChatState::{
    resource: state.resource,
    title: state.title,
    status: next_status,
    modified_at: state.modified_at,
    working_directories: state.working_directories,
    turns: next_turns,
    active_turn: None,
  }
}

///|
/// 对话频道纯 Reducer（`ahp-chat:`）：覆盖完整 Turn / 文本 / 思考 / 工具调用 / 用量 / 错误状态转移。
pub fn reduce_chat(state : ChatState, action : Json) -> ChatState {
  guard action is Object(obj) else { return state }
  guard json_str(obj, "type") is Some(kind) else { return state }

  match kind {
    "chat/turnStarted" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      guard json_str(obj, "startedAt") is Some(started_at) else { return state }
      guard obj.get("message") is Some(msg) else { return state }
      let active = ActiveTurn::{
        id: turn_id,
        started_at,
        message: msg,
        response_parts: [],
        usage: None,
      }
      let next_status = with_status_flag(
        derive_chat_status(state.status, Some(active), false),
        status_is_read,
        false,
      )
      ChatState::{
        ..state,
        turns: state.turns.copy(),
        status: next_status,
        modified_at: started_at,
        active_turn: Some(active),
      }
    }
    "chat/responsePart" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      guard state.active_turn is Some(active) && active.id == turn_id else {
        return state
      }
      guard obj.get("part") is Some(raw_part) &&
        parse_response_part(raw_part) is Some(part) else {
        return state
      }
      let next_parts = active.response_parts.copy()
      next_parts.push(part)
      let next_active = ActiveTurn::{ ..active, response_parts: next_parts }
      ChatState::{
        ..state,
        turns: state.turns.copy(),
        active_turn: Some(next_active),
      }
    }
    "chat/delta" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      guard json_str(obj, "partId") is Some(part_id) else { return state }
      guard json_str(obj, "content") is Some(chunk) else { return state }
      guard state.active_turn is Some(active) && active.id == turn_id else {
        return state
      }
      let next_parts = active.response_parts.map(part => {
        match part {
          ResponsePart::Markdown(p) if p.id == part_id =>
            ResponsePart::Markdown(MarkdownPart::{
              id: p.id,
              content: p.content + chunk,
            })
          other => other
        }
      })
      ChatState::{
        ..state,
        turns: state.turns.copy(),
        active_turn: Some(ActiveTurn::{ ..active, response_parts: next_parts }),
      }
    }
    "chat/reasoning" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      guard json_str(obj, "partId") is Some(part_id) else { return state }
      guard json_str(obj, "content") is Some(chunk) else { return state }
      guard state.active_turn is Some(active) && active.id == turn_id else {
        return state
      }
      let next_parts = active.response_parts.map(part => {
        match part {
          ResponsePart::Reasoning(p) if p.id == part_id =>
            ResponsePart::Reasoning(ReasoningPart::{
              id: p.id,
              content: p.content + chunk,
            })
          other => other
        }
      })
      ChatState::{
        ..state,
        turns: state.turns.copy(),
        active_turn: Some(ActiveTurn::{ ..active, response_parts: next_parts }),
      }
    }
    "chat/toolCallStart" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      guard json_str(obj, "toolCallId") is Some(tool_call_id) else {
        return state
      }
      guard state.active_turn is Some(active) && active.id == turn_id else {
        return state
      }
      let tool_name = json_str(obj, "toolName").unwrap_or(tool_call_id)
      let display_name = json_str(obj, "displayName").unwrap_or(tool_name)
      let tc = ToolCallPart::{
        tool_call_id,
        tool_name,
        display_name,
        status: "streaming",
        invocation_message: display_name,
        tool_input: None,
        confirmed: None,
        options: None,
        success: None,
        past_tense_message: None,
        content: None,
        cancellation_reason: None,
      }
      let next_parts = active.response_parts.copy()
      next_parts.push(ResponsePart::ToolCall(tc))
      ChatState::{
        ..state,
        turns: state.turns.copy(),
        active_turn: Some(ActiveTurn::{ ..active, response_parts: next_parts }),
      }
    }
    "chat/toolCallReady" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      guard json_str(obj, "toolCallId") is Some(tool_call_id) else {
        return state
      }
      guard state.active_turn is Some(active) && active.id == turn_id else {
        return state
      }
      let invocation_msg = json_str(obj, "invocationMessage")
      let tool_input = json_str(obj, "toolInput")
      let confirmed = json_str(obj, "confirmed")
      let options : Array[Json]? = match obj.get("options") {
        Some(Array(opts)) => Some(opts)
        _ => None
      }
      let next_tc_status = if confirmed is Some(_) {
        "running"
      } else {
        "pending-confirmation"
      }
      let (next_parts, found) = update_tool_call_in_parts(
        active.response_parts,
        tool_call_id,
        tc => ToolCallPart::{
          ..tc,
          status: next_tc_status,
          invocation_message: invocation_msg.unwrap_or(tc.invocation_message),
          tool_input: match tool_input {
            Some(_) => tool_input
            None => tc.tool_input
          },
          confirmed,
          options: if confirmed is Some(_) { None } else { options },
        },
      )
      if !found {
        return state
      }
      let next_active = ActiveTurn::{ ..active, response_parts: next_parts }
      let next_status = derive_chat_status(
        state.status,
        Some(next_active),
        false,
      )
      ChatState::{
        ..state,
        turns: state.turns.copy(),
        status: next_status,
        active_turn: Some(next_active),
      }
    }
    "chat/toolCallConfirmed" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      guard json_str(obj, "toolCallId") is Some(tool_call_id) else {
        return state
      }
      guard state.active_turn is Some(active) && active.id == turn_id else {
        return state
      }
      let approved = json_bool(obj, "approved").unwrap_or(false)
      let confirmed_reason = json_str(obj, "confirmed").unwrap_or("user-action")
      let deny_reason = json_str(obj, "reason").unwrap_or("denied")
      let (next_parts, found) = update_tool_call_in_parts(
        active.response_parts,
        tool_call_id,
        tc => if approved {
          ToolCallPart::{
            ..tc,
            status: "running",
            confirmed: Some(confirmed_reason),
            options: None,
          }
        } else {
          ToolCallPart::{
            ..tc,
            status: "cancelled",
            options: None,
            cancellation_reason: Some(deny_reason),
          }
        },
      )
      if !found {
        return state
      }
      let next_active = ActiveTurn::{ ..active, response_parts: next_parts }
      let next_status = derive_chat_status(
        state.status,
        Some(next_active),
        false,
      )
      ChatState::{
        ..state,
        turns: state.turns.copy(),
        status: next_status,
        active_turn: Some(next_active),
      }
    }
    "chat/toolCallComplete" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      guard json_str(obj, "toolCallId") is Some(tool_call_id) else {
        return state
      }
      guard state.active_turn is Some(active) && active.id == turn_id else {
        return state
      }
      guard obj.get("result") is Some(Object(res_obj)) else { return state }
      let success = json_bool(res_obj, "success").unwrap_or(true)
      let past_tense = json_str(res_obj, "pastTenseMessage")
      let blocks : Array[Json]? = match res_obj.get("content") {
        Some(Array(arr)) => Some(arr)
        _ => None
      }
      let (next_parts, found) = update_tool_call_in_parts(
        active.response_parts,
        tool_call_id,
        tc => ToolCallPart::{
          ..tc,
          status: "completed",
          options: None,
          success: Some(success),
          past_tense_message: match past_tense {
            Some(_) => past_tense
            None => Some(tc.invocation_message)
          },
          content: blocks,
        },
      )
      if !found {
        return state
      }
      let next_active = ActiveTurn::{ ..active, response_parts: next_parts }
      let next_status = derive_chat_status(
        state.status,
        Some(next_active),
        false,
      )
      ChatState::{
        ..state,
        turns: state.turns.copy(),
        status: next_status,
        active_turn: Some(next_active),
      }
    }
    "chat/usage" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      guard state.active_turn is Some(active) && active.id == turn_id else {
        return state
      }
      guard obj.get("usage") is Some(usage) else { return state }
      ChatState::{
        ..state,
        turns: state.turns.copy(),
        active_turn: Some(ActiveTurn::{ ..active, usage: Some(usage) }),
      }
    }
    "chat/turnComplete" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      let duration = json_int64(obj, "duration").unwrap_or(0L)
      finalize_chat_turn(state, turn_id, TurnState::Complete, duration, None)
    }
    "chat/turnCancelled" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      let duration = json_int64(obj, "duration").unwrap_or(0L)
      finalize_chat_turn(state, turn_id, TurnState::Cancelled, duration, None)
    }
    "chat/error" => {
      guard json_str(obj, "turnId") is Some(turn_id) else { return state }
      let duration = json_int64(obj, "duration").unwrap_or(0L)
      finalize_chat_turn(
        state,
        turn_id,
        TurnState::Error,
        duration,
        obj.get("part"),
      )
    }
    "chat/isReadChanged" =>
      match json_bool(obj, "isRead") {
        Some(is_read) =>
          ChatState::{
            ..state,
            turns: state.turns.copy(),
            status: with_status_flag(state.status, status_is_read, is_read),
          }
        None => state
      }
    _ => state
  }
}
