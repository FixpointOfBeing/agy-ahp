///|
/// 对话频道纯 Reducer（`ahp-chat:`）：每个动作拆分为独立小函数，由末尾的 `reduce_chat` 统一显式 `match` 分发。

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
  current_status : Int32,
  active_turn : ActiveTurn?,
  terminal_error : Bool,
) -> Int32 {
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
/// 提取与 `action.turnId` 匹配的当前进行中 Turn；若无活跃 Turn 或 ID 不匹配则返回 `None`。
fn matching_active_turn(
  state : ChatState,
  obj : Map[String, Json],
) -> ActiveTurn? {
  guard json_str(obj, "turnId") is Some(turn_id) else { return None }
  guard state.active_turn is Some(active) && active.id == turn_id else {
    return None
  }
  Some(active)
}

///|
/// 用更新后的 `ActiveTurn` 生成新 `ChatState`，并自动重算 `InProgress` / `InputNeeded` 状态位。
fn with_active_turn(state : ChatState, next_active : ActiveTurn) -> ChatState {
  let next_status = derive_chat_status(state.status, Some(next_active), false)
  ChatState::{
    ..state,
    turns: state.turns.copy(),
    status: next_status,
    active_turn: Some(next_active),
  }
}

///|
fn parse_response_part(json : Json) -> ResponsePart? {
  guard json is Object(obj) else { return None }
  guard json_str(obj, "id") is Some(id) else { return None }
  let content = json_str(obj, "content").unwrap_or("")
  match json_str(obj, "kind") {
    Some("markdown") =>
      Some(ResponsePart::Markdown(MarkdownPart::{ id, content, }))
    Some("reasoning") =>
      Some(ResponsePart::Reasoning(ReasoningPart::{ id, content, }))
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
fn reduce_chat_turn_started(
  state : ChatState,
  obj : Map[String, Json],
) -> ChatState {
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

///|
fn reduce_chat_response_part(
  state : ChatState,
  obj : Map[String, Json],
) -> ChatState {
  guard matching_active_turn(state, obj) is Some(active) else { return state }
  guard obj.get("part") is Some(raw_part) &&
    parse_response_part(raw_part) is Some(part) else {
    return state
  }
  let next_parts = active.response_parts.copy()
  next_parts.push(part)
  with_active_turn(state, ActiveTurn::{ ..active, response_parts: next_parts, })
}

///|
fn reduce_chat_delta(state : ChatState, obj : Map[String, Json]) -> ChatState {
  guard matching_active_turn(state, obj) is Some(active) else { return state }
  guard json_str(obj, "partId") is Some(part_id) else { return state }
  guard json_str(obj, "content") is Some(chunk) else { return state }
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
  with_active_turn(state, ActiveTurn::{ ..active, response_parts: next_parts, })
}

///|
fn reduce_chat_reasoning(
  state : ChatState,
  obj : Map[String, Json],
) -> ChatState {
  guard matching_active_turn(state, obj) is Some(active) else { return state }
  guard json_str(obj, "partId") is Some(part_id) else { return state }
  guard json_str(obj, "content") is Some(chunk) else { return state }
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
  with_active_turn(state, ActiveTurn::{ ..active, response_parts: next_parts, })
}

///|
fn reduce_chat_tool_start(
  state : ChatState,
  obj : Map[String, Json],
) -> ChatState {
  guard matching_active_turn(state, obj) is Some(active) else { return state }
  guard json_str(obj, "toolCallId") is Some(tool_call_id) else { return state }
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
  with_active_turn(state, ActiveTurn::{ ..active, response_parts: next_parts, })
}

///|
fn reduce_chat_tool_ready(
  state : ChatState,
  obj : Map[String, Json],
) -> ChatState {
  guard matching_active_turn(state, obj) is Some(active) else { return state }
  guard json_str(obj, "toolCallId") is Some(tool_call_id) else { return state }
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
      tool_input: if tool_input is Some(_) {
        tool_input
      } else {
        tc.tool_input
      },
      confirmed,
      options: if confirmed is Some(_) {
        None
      } else {
        options
      },
    },
  )
  if !found {
    return state
  }
  with_active_turn(state, ActiveTurn::{ ..active, response_parts: next_parts, })
}

///|
fn reduce_chat_tool_confirmed(
  state : ChatState,
  obj : Map[String, Json],
) -> ChatState {
  guard matching_active_turn(state, obj) is Some(active) else { return state }
  guard json_str(obj, "toolCallId") is Some(tool_call_id) else { return state }
  let approved = json_bool(obj, "approved").unwrap_or(false)
  let confirmed_reason = json_str(obj, "confirmed").unwrap_or("user-action")
  let deny_reason = json_str(obj, "reason").unwrap_or("denied")
  let (next_parts, found) = update_tool_call_in_parts(
    active.response_parts,
    tool_call_id,
    tc => {
      if approved {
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
      }
    },
  )
  if !found {
    return state
  }
  with_active_turn(state, ActiveTurn::{ ..active, response_parts: next_parts, })
}

///|
fn reduce_chat_tool_complete(
  state : ChatState,
  obj : Map[String, Json],
) -> ChatState {
  guard matching_active_turn(state, obj) is Some(active) else { return state }
  guard json_str(obj, "toolCallId") is Some(tool_call_id) else { return state }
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
      past_tense_message: if past_tense is Some(_) {
        past_tense
      } else {
        Some(tc.invocation_message)
      },
      content: blocks,
    },
  )
  if !found {
    return state
  }
  with_active_turn(state, ActiveTurn::{ ..active, response_parts: next_parts, })
}

///|
fn reduce_chat_usage(state : ChatState, obj : Map[String, Json]) -> ChatState {
  guard matching_active_turn(state, obj) is Some(active) else { return state }
  guard obj.get("usage") is Some(usage) else { return state }
  with_active_turn(state, ActiveTurn::{ ..active, usage: Some(usage), })
}

///|
fn reduce_chat_turn_end(
  state : ChatState,
  obj : Map[String, Json],
  turn_state : TurnState,
) -> ChatState {
  guard matching_active_turn(state, obj) is Some(active) else { return state }
  let duration = json_int64(obj, "duration").unwrap_or(0L)
  let clamped_duration = if duration < 0L { 0L } else { duration }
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
  if turn_state == TurnState::Error && obj.get("part") is Some(err) {
    final_parts.push(ResponsePart::Error(err))
  }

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
    ..state,
    status: next_status,
    turns: next_turns,
    active_turn: None,
  }
}

///|
fn reduce_chat_is_read(state : ChatState, obj : Map[String, Json]) -> ChatState {
  guard json_bool(obj, "isRead") is Some(is_read) else { return state }
  ChatState::{
    ..state,
    turns: state.turns.copy(),
    status: with_status_flag(state.status, status_is_read, is_read),
  }
}

///|
fn reduce_chat_is_archived(
  state : ChatState,
  obj : Map[String, Json],
) -> ChatState {
  guard json_bool(obj, "isArchived") is Some(is_archived) else { return state }
  ChatState::{
    ..state,
    turns: state.turns.copy(),
    status: with_status_flag(state.status, status_is_archived, is_archived),
  }
}

///|
/// 截断已完成的历史轮次并清除进行中状态；未传 `turnId` 时清空全部轮次，未知 `turnId` 保持原状态。
fn reduce_chat_truncated(
  state : ChatState,
  obj : Map[String, Json],
) -> ChatState {
  let next_turns : Array[CompletedTurn] = match obj.get("turnId") {
    None | Some(Null) => []
    Some(String(turn_id)) => {
      let mut match_idx : Int32? = None
      for i = 0; i < state.turns.length(); i = i + 1 {
        if state.turns[i].id == turn_id {
          match_idx = Some(i)
          break
        }
      }
      guard match_idx is Some(idx) else { return state }
      let kept : Array[CompletedTurn] = []
      for i = 0; i <= idx; i = i + 1 {
        kept.push(state.turns[i])
      }
      kept
    }
    Some(_) => return state
  }
  let next_status = derive_chat_status(state.status, None, false)
  ChatState::{
    ..state,
    status: next_status,
    turns: next_turns,
    active_turn: None,
  }
}

///|
fn reduce_chat_config_changed(
  state : ChatState,
  obj : Map[String, Json],
) -> ChatState {
  guard obj.get("config") is Some(Object(patch)) else { return state }
  let replace = json_bool(obj, "replace").unwrap_or(false)
  let merged : Map[String, Json] = Map([])
  if !replace && state.config_values is Some(Object(existing)) {
    for k, v in existing {
      merged[k] = v
    }
  }
  for k, v in patch {
    merged[k] = v
  }
  ChatState::{
    ..state,
    turns: state.turns.copy(),
    config_values: Some(Json::object(merged)),
  }
}

///|
/// 对话频道纯 Reducer（`ahp-chat:`）。
pub fn reduce_chat(state : ChatState, action : Json) -> ChatState {
  guard action is Object(obj) else { return state }
  guard json_str(obj, "type") is Some(kind) else { return state }
  match kind {
    "chat/turnStarted" => reduce_chat_turn_started(state, obj)
    "chat/responsePart" => reduce_chat_response_part(state, obj)
    "chat/delta" => reduce_chat_delta(state, obj)
    "chat/reasoning" => reduce_chat_reasoning(state, obj)
    "chat/toolCallStart" => reduce_chat_tool_start(state, obj)
    "chat/toolCallReady" => reduce_chat_tool_ready(state, obj)
    "chat/toolCallConfirmed" => reduce_chat_tool_confirmed(state, obj)
    "chat/toolCallComplete" => reduce_chat_tool_complete(state, obj)
    "chat/usage" => reduce_chat_usage(state, obj)
    "chat/turnComplete" => reduce_chat_turn_end(state, obj, TurnState::Complete)
    "chat/turnCancelled" =>
      reduce_chat_turn_end(state, obj, TurnState::Cancelled)
    "chat/error" => reduce_chat_turn_end(state, obj, TurnState::Error)
    "chat/isReadChanged" => reduce_chat_is_read(state, obj)
    "chat/isArchivedChanged" => reduce_chat_is_archived(state, obj)
    "chat/configChanged" => reduce_chat_config_changed(state, obj)
    "chat/truncated" => reduce_chat_truncated(state, obj)
    _ => state
  }
}
