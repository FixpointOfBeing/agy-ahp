///|
/// ACP 流式事件（文本/思考/工具/用量）到 AHP 的实时映射、工具权限双向审批与 Prompt 执行循环。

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
async fn AhpHost::route_acp_permission(
  self : AhpHost,
  req : @acp.PermissionRequest,
) -> @acp.PermissionOutcome {
  guard self.acp_session_to_chat.get(req.session_id) is Some(chat_uri) else {
    return @acp.PermissionOutcome::Cancelled
  }
  guard self.chats.get(chat_uri) is Some(chat) else {
    return @acp.PermissionOutcome::Cancelled
  }
  guard chat.acp_session is Some(acp_sess) else {
    return @acp.PermissionOutcome::Cancelled
  }
  self.handle_acp_permission(chat_uri, chat, acp_sess, req)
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
/// 若工具尚未进入 running 态，发送一次 `confirmed="not-needed"` 的 `chat/toolCallReady`（幂等防重）。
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
  // status == "pending" 时可能紧随 session/request_permission，绝不抢发 confirmed="not-needed"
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
/// 响应 ACP 反向请求 `session/request_permission`：向 VS Code 弹出审批卡片并挂起等待用户决定。
async fn AhpHost::handle_acp_permission(
  self : AhpHost,
  chat_uri : String,
  chat : ChatRecord,
  acp_sess : AcpChatSession,
  req : @acp.PermissionRequest,
) -> @acp.PermissionOutcome {
  guard chat.state.active_turn is Some(active) else {
    return @acp.PermissionOutcome::Cancelled
  }
  let turn_id = active.id
  acp_sess.markdown_part_id = None
  acp_sess.reasoning_part_id = None
  acp_sess.tool_titles[req.tool_call_id] = req.title
  if format_tool_json(req.raw_input) is Some(inp) {
    acp_sess.tool_inputs[req.tool_call_id] = inp
  }

  self.ensure_tool_started(
    chat_uri,
    acp_sess,
    turn_id,
    req.tool_call_id,
    req.tool_name.unwrap_or(req.tool_call_id),
    req.title,
  )

  let ahp_options : Array[Json] = req.options.map(opt => {
    let kind = if opt.kind.has_prefix("allow") { "approve" } else { "deny" }
    Json::object({
      "id": Json::string(opt.option_id),
      "label": Json::string(opt.name),
      "kind": Json::string(kind),
    })
  })
  self.apply_and_broadcast_action(
    chat_uri,
    @ahp.action_chat_tool_call_ready(
      turn_id,
      req.tool_call_id,
      req.title,
      tool_input?=acp_sess.tool_inputs.get(req.tool_call_id),
      options=ahp_options,
    ),
  )
  self.sync_chat_summary(chat)

  let reply : @aqueue.Queue[@acp.PermissionOutcome] = @aqueue.Queue(
    kind=Unbounded,
  )
  acp_sess.pending_permissions[req.tool_call_id] = PendingPermission::{
    turn_id,
    options: req.options,
    reply,
  }
  reply.get()
}

///|
/// 从用户提交的 `selectedOptionId` 或 `approved` 布尔值中解析出对应的 ACP `optionId`。
fn resolve_permission_option_id(
  action_obj : Map[String, Json],
  approved : Bool,
  options : Array[@acp.PermissionOption],
) -> String? {
  if action_obj.get("selectedOptionId") is Some(String(id)) {
    return Some(id)
  }
  for opt in options {
    if opt.kind.has_prefix("allow") == approved {
      return Some(opt.option_id)
    }
  }
  None
}

///|
/// 处理客户端通过 `dispatchAction(chat/toolCallConfirmed)` 提交的权限审批决定。
async fn AhpHost::handle_tool_call_confirmed(
  self : AhpHost,
  chat : ChatRecord,
  action_obj : Map[String, Json],
  raw_action : Json,
  origin : @ahp.ActionOrigin,
) -> Unit {
  guard chat.acp_session is Some(acp_sess) else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="no active ACP session for tool confirmation",
    )
    return
  }
  guard action_obj.get("toolCallId") is Some(String(tool_call_id)) else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="missing toolCallId",
    )
    return
  }
  guard acp_sess.pending_permissions.get(tool_call_id) is Some(pending) else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="permission request is not pending",
    )
    return
  }
  if action_obj.get("turnId") is Some(String(tid)) && tid != pending.turn_id {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="turnId does not match pending permission request",
    )
    return
  }

  let approved = action_obj.get("approved") is Some(True)
  let selected_id = resolve_permission_option_id(
    action_obj,
    approved,
    pending.options,
  )

  acp_sess.pending_permissions.remove(tool_call_id)
  if approved {
    acp_sess.running_tools.insert(tool_call_id)
  }
  self.apply_and_broadcast_action(chat.resource, raw_action, origin~)
  self.sync_chat_summary(chat)

  let outcome = match selected_id {
    Some(id) => @acp.PermissionOutcome::Selected(id)
    None => @acp.PermissionOutcome::Cancelled
  }
  let _ = pending.reply.try_put(outcome)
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
