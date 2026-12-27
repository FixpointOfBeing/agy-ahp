///|
/// ACP 流式事件（文本 / 思考 / 工具调用 / 用量）到 AHP 频道动作的实时映射与 Prompt 主循环。
///
/// ACP 工具调用在协议上有两条路径，映射到 AHP 时必须保证每个工具只发一次 `chat/toolCallReady`：
///
/// 1. 免审批自动执行（如只读 `read_file`）：
///    - ACP: `tool_call(in_progress)` ──▶ `tool_call_update(completed)`
///    - AHP: `toolCallStart` ──▶ `toolCallReady(confirmed="not-needed")` ──▶ `toolCallComplete`
///
/// 2. 需用户审批（如执行终端命令，详见 `acp_permission.mbt`）：
///    - ACP: `tool_call(pending)` ──▶ `session/request_permission` ──▶ `tool_call_update(in_progress)` ──▶ `completed`
///    - AHP: `toolCallStart` ───────▶ `toolCallReady(options)` ──────▶ [用户批准: `toolCallConfirmed`] ──▶ `toolCallComplete`
///
/// 因此：
/// - `started_tools` 记录已发过 `toolCallStart` 的工具 ID（幂等）；
/// - `running_tools` 记录已进入执行态的工具 ID：`pending` 阶段不入集合、不抢发 `Ready`；
///   用户批准时提前记入集合，使后续到达的 `in_progress` 不会重复发第二次 `toolCallReady`。

///|
async fn AhpHost::route_acp_update(
  self : AhpHost,
  note : @acp.SessionNotification,
) -> Unit {
  guard self.acp_session_to_chat.get(note.session_id) is Some(chat_uri) else {
    return
  }
  guard self.chats.get(chat_uri) is Some(chat) else { return }
  guard chat.acp_session is Some(acp_sess) else { return }
  self.handle_acp_update(chat_uri, chat, acp_sess, note)
}

///|
/// 确保工具调用已通过 `chat/toolCallStart` 注册（幂等）。
async fn AhpHost::ensure_tool_started(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  turn_id : String,
  tool_call_id : String,
  tool_name : String,
  title : String,
) -> Unit {
  if acp_sess.started_tools.contains(tool_call_id) {
    return
  }
  acp_sess.started_tools.insert(tool_call_id)
  self.apply_and_broadcast_action(
    chat_uri,
    @ahp.action_chat_tool_call_start(turn_id, tool_call_id, tool_name, title),
  )
}

///|
/// 若工具尚未进入执行态，发送一次免审批的 `chat/toolCallReady(confirmed="not-needed")`。
async fn AhpHost::emit_tool_ready_once(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  turn_id : String,
  tool_call_id : String,
  title : String,
) -> Unit {
  if acp_sess.running_tools.contains(tool_call_id) {
    return
  }
  acp_sess.running_tools.insert(tool_call_id)
  // MoonBit 语法注记：`key?=expr` 表示将 `Option[T]` 传给可选参数 `key? : T`（`None` 时自动省略该参数）
  self.apply_and_broadcast_action(
    chat_uri,
    @ahp.action_chat_tool_call_ready(
      turn_id,
      tool_call_id,
      title,
      tool_input?=acp_sess.tool_inputs.get(tool_call_id),
      confirmed="not-needed",
    ),
  )
}

///|
async fn AhpHost::emit_tool_completed(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  turn_id : String,
  tool_call_id : String,
  title : String,
  status : String?,
  raw_output : Json?,
) -> Unit {
  acp_sess.running_tools.remove(tool_call_id)
  let ok = status == Some("completed")
  self.apply_and_broadcast_action(
    chat_uri,
    @ahp.action_chat_tool_call_complete(
      turn_id,
      tool_call_id,
      ok,
      title,
      output_text?=format_tool_json(raw_output),
    ),
  )
}

///|
async fn AhpHost::append_acp_markdown_chunk(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  turn_id : String,
  text : String,
) -> Unit {
  acp_sess.reasoning_part_id = None
  let part_id = match acp_sess.markdown_part_id {
    Some(existing) => existing
    None => {
      let created_id = "part-\{self.next_part_seq}"
      self.next_part_seq += 1
      acp_sess.markdown_part_id = Some(created_id)
      self.apply_and_broadcast_action(
        chat_uri,
        @ahp.action_chat_response_part(
          turn_id,
          @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{
            id: created_id,
            content: "",
          }),
        ),
      )
      created_id
    }
  }
  self.apply_and_broadcast_action(
    chat_uri,
    @ahp.action_chat_delta(turn_id, part_id, text),
  )
}

///|
async fn AhpHost::append_acp_thought_chunk(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  turn_id : String,
  text : String,
) -> Unit {
  acp_sess.markdown_part_id = None
  let part_id = match acp_sess.reasoning_part_id {
    Some(existing) => existing
    None => {
      let created_id = "thought-\{self.next_part_seq}"
      self.next_part_seq += 1
      acp_sess.reasoning_part_id = Some(created_id)
      self.apply_and_broadcast_action(
        chat_uri,
        @ahp.action_chat_response_part(
          turn_id,
          @ahp.ResponsePart::Reasoning(@ahp.ReasoningPart::{
            id: created_id,
            content: "",
          }),
        ),
      )
      created_id
    }
  }
  self.apply_and_broadcast_action(
    chat_uri,
    @ahp.action_chat_reasoning(turn_id, part_id, text),
  )
}

///|
async fn AhpHost::handle_acp_tool_call(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  turn_id : String,
  ev : @acp.ToolCallEvent,
) -> Unit {
  acp_sess.markdown_part_id = None
  acp_sess.reasoning_part_id = None
  let title = ev.title.unwrap_or(ev.tool_call_id)
  acp_sess.tool_titles[ev.tool_call_id] = title
  if format_tool_json(ev.raw_input) is Some(inp) {
    acp_sess.tool_inputs[ev.tool_call_id] = inp
  }
  self.ensure_tool_started(
    chat_uri,
    acp_sess,
    turn_id,
    ev.tool_call_id,
    ev.tool_name.unwrap_or(ev.tool_call_id),
    title,
  )
  let is_executing_or_done = ev.status == Some("in_progress") ||
    ev.status == Some("completed") ||
    ev.status == Some("failed")
  if is_executing_or_done {
    self.emit_tool_ready_once(chat_uri, acp_sess, turn_id, ev.tool_call_id, title)
  }
  if ev.status == Some("completed") || ev.status == Some("failed") {
    self.emit_tool_completed(
      chat_uri,
      acp_sess,
      turn_id,
      ev.tool_call_id,
      title,
      ev.status,
      ev.raw_output,
    )
  }
}

///|
async fn AhpHost::handle_acp_tool_update(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  turn_id : String,
  ev : @acp.ToolCallEvent,
) -> Unit {
  if ev.title is Some(t) {
    acp_sess.tool_titles[ev.tool_call_id] = t
  }
  if format_tool_json(ev.raw_input) is Some(inp) {
    acp_sess.tool_inputs[ev.tool_call_id] = inp
  }
  let title = acp_sess.tool_titles
    .get(ev.tool_call_id)
    .unwrap_or(ev.tool_call_id)
  self.ensure_tool_started(
    chat_uri,
    acp_sess,
    turn_id,
    ev.tool_call_id,
    ev.tool_name.unwrap_or(ev.tool_call_id),
    title,
  )
  if ev.status == Some("in_progress") {
    self.emit_tool_ready_once(chat_uri, acp_sess, turn_id, ev.tool_call_id, title)
  } else if ev.status == Some("completed") || ev.status == Some("failed") {
    self.emit_tool_completed(
      chat_uri,
      acp_sess,
      turn_id,
      ev.tool_call_id,
      title,
      ev.status,
      ev.raw_output,
    )
  }
}

///|
/// 将单条 ACP `session/update` 通过纯 Reducer 同步更新内存状态树并实时广播到 AHP。
async fn AhpHost::handle_acp_update(
  self : AhpHost,
  chat_uri : String,
  chat : ChatRecord,
  acp_sess : AcpChatSession,
  note : @acp.SessionNotification,
) -> Unit {
  if note.update is @acp.SessionUpdate::SessionInfoUpdate(Some(title)) {
    chat.state.title = title
    if self.sessions.get(chat.session_resource) is Some(session) {
      session.modified_at = now_iso()
      self.apply_and_broadcast_action(
        session.resource,
        @ahp.action_session_title_changed(title),
      )
    }
    self.sync_chat_summary(chat)
    return
  }
  if note.update is @acp.SessionUpdate::CurrentModeUpdate(mode_id) {
    if self.sessions.get(chat.session_resource) is Some(session) {
      self.apply_and_broadcast_action(
        session.resource,
        Json::object({
          "type": Json::string("session/configChanged"),
          "config": Json::object({ "mode": Json::string(mode_id) }),
        }),
      )
    }
    return
  }

  guard chat.state.active_turn is Some(active) else { return }
  let turn_id = active.id

  match note.update {
    AgentMessageChunk(text) =>
      self.append_acp_markdown_chunk(chat_uri, acp_sess, turn_id, text)
    AgentThoughtChunk(text) =>
      self.append_acp_thought_chunk(chat_uri, acp_sess, turn_id, text)
    ToolCall(ev) => self.handle_acp_tool_call(chat_uri, acp_sess, turn_id, ev)
    ToolCallUpdate(ev) =>
      self.handle_acp_tool_update(chat_uri, acp_sess, turn_id, ev)
    UsageUpdate(u) =>
      self.apply_and_broadcast_action(
        chat_uri,
        @ahp.action_chat_usage(
          turn_id,
          input_tokens?=u.input_tokens,
          output_tokens?=u.output_tokens,
          used?=u.used,
          size?=u.size,
        ),
      )
    _ => ()
  }
}

///|
/// 通过真实 ACP v1 会话执行一轮对话，并将流式结果、取消或错误通过纯 Reducer 映射回 AHP。
async fn AhpHost::run_acp_prompt(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  turn_id : String,
  user_text : String,
  requested_model : String?,
  started_ms : Int64,
) -> Unit {
  acp_sess.markdown_part_id = None
  acp_sess.reasoning_part_id = None
  self.switch_acp_model_if_needed(acp_sess, requested_model)

  let prompt_result : Result[String, Error] = try {
    Ok(acp_sess.client.prompt(acp_sess.acp_session_id, user_text))
  } catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      Err(err)
    }
  }

  acp_sess.markdown_part_id = None
  acp_sess.reasoning_part_id = None

  if !self.is_turn_active(chat_uri, turn_id) {
    return
  }
  let elapsed = now_ms() - started_ms
  let duration = if elapsed < 0L { 0L } else { elapsed }
  guard self.chats.get(chat_uri) is Some(chat) else { return }
  chat.state.modified_at = now_iso()

  let terminal_action = match prompt_result {
    Ok("cancelled") => @ahp.action_chat_turn_cancelled(turn_id, duration)
    Ok(_) => @ahp.action_chat_turn_complete(turn_id, duration)
    Err(err) =>
      @ahp.action_chat_error(
        turn_id,
        duration,
        "acp_error",
        format_bridge_error(err),
      )
  }
  self.apply_and_broadcast_action(chat_uri, terminal_action)
  self.sync_chat_summary(chat)
}
