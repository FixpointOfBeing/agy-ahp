///|
/// `dispatchAction` 分发、Turn 启动/结束/取消与工具权限确认闭环。

///|
fn derive_short_title(text : String) -> String {
  let buf = StringBuilder()
  let mut count = 0
  for ch in text {
    if count >= 36 {
      buf.write_string("...")
      break
    }
    if ch == '\n' || ch == '\r' {
      buf.write_char(' ')
    } else {
      buf.write_char(ch)
    }
    count += 1
  }
  let raw = buf.to_string().trim().to_owned()
  if raw.length() == 0 {
    "Chat"
  } else {
    raw
  }
}

///|
fn AhpHost::is_turn_active(
  self : AhpHost,
  chat_uri : String,
  turn_id : String,
) -> Bool {
  match self.chats.get(chat_uri) {
    Some(chat) =>
      match chat.state.active_turn {
        Some(active) => active.id == turn_id
        None => false
      }
    None => false
  }
}

///|
fn extract_requested_model(msg_obj : Map[String, Json]) -> String? {
  match msg_obj.get("model") {
    Some(Object(model_obj)) =>
      match model_obj.get("id") {
        Some(String(id)) if id.length() > 0 => Some(id)
        _ => None
      }
    _ => None
  }
}

///|
async fn AhpHost::finish_turn(
  self : AhpHost,
  chat_uri : String,
  turn_id : String,
  terminal_action : Json,
) -> Unit {
  if !self.is_turn_active(chat_uri, turn_id) {
    return
  }
  guard self.chats.get(chat_uri) is Some(chat) else { return }
  if chat.active_ctx is Some(ctx) {
    ctx.cancel_all_approvals()
    chat.active_ctx = None
  }
  chat.state.modified_at = now_iso()
  self.apply_and_broadcast_action(chat_uri, terminal_action)
  self.sync_chat_summary(chat)
}

///|
async fn AhpHost::handle_chat_turn_started(
  self : AhpHost,
  conn_group : @async.TaskGroup[Unit],
  chat : ChatRecord,
  action_obj : Map[String, Json],
  raw_action : Json,
  origin : @ahp.ActionOrigin,
) -> Unit {
  guard action_obj.get("turnId") is Some(String(turn_id)) &&
    turn_id.length() > 0 else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="turnId must be a non-empty string",
    )
    return
  }
  guard action_obj.get("startedAt") is Some(String(started_at)) &&
    started_at.length() > 0 else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="startedAt must be an ISO timestamp string",
    )
    return
  }
  guard action_obj.get("message") is Some(Object(msg_obj)) else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="message must be an object",
    )
    return
  }
  guard msg_obj.get("text") is Some(String(user_text)) else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="message.text must be a string",
    )
    return
  }
  if chat.state.active_turn is Some(_) {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="a turn is already active",
    )
    return
  }

  let is_first_turn = chat.state.turns.length() == 0
  self.apply_and_broadcast_action(chat.resource, raw_action, origin~)
  if is_first_turn {
    let short_title = derive_short_title(user_text)
    chat.state.title = short_title
    if self.sessions.get(chat.session_resource) is Some(session) {
      session.state.title = short_title
    }
  }
  self.sync_chat_summary(chat)

  let ctx = TurnContext::new(
    self,
    chat.session_resource,
    chat.resource,
    turn_id,
    now_ms(),
  )
  chat.active_ctx = Some(ctx)

  let req = TurnRequest::{
    session_channel: chat.session_resource,
    chat_channel: chat.resource,
    turn_id,
    started_at,
    text: user_text,
    model_id: extract_requested_model(msg_obj),
    working_directories: chat.state.working_directories,
  }
  let spawn_group = match self.bg_group {
    Some(g) => g
    None => conn_group
  }
  let turn_fn = self.hooks.on_turn
  spawn_group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    turn_fn(ctx, req)
  })
}

///|
async fn AhpHost::handle_chat_turn_cancelled(
  self : AhpHost,
  chat : ChatRecord,
  action_obj : Map[String, Json],
  raw_action : Json,
  origin : @ahp.ActionOrigin,
) -> Unit {
  guard action_obj.get("turnId") is Some(String(turn_id)) else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="missing turnId",
    )
    return
  }
  if !self.is_turn_active(chat.resource, turn_id) {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="turn is not active",
    )
    return
  }
  if chat.active_ctx is Some(ctx) {
    ctx.cancel_all_approvals()
    chat.active_ctx = None
  }
  chat.state.modified_at = now_iso()
  self.apply_and_broadcast_action(chat.resource, raw_action, origin~)
  self.sync_chat_summary(chat)

  if self.hooks.on_turn_cancelled is Some(cancel_hook) {
    cancel_hook(chat.resource, turn_id)
  }
}

///|
/// 校验并解析审批选项 ID：客户端显式传 `selectedOptionId` 时必须命中 `choices`，
/// 未传时按 `approved` 布尔值自动选择首个匹配的选项。
fn resolve_selected_choice_id(
  action_obj : Map[String, Json],
  approved : Bool,
  choices : Array[PermissionChoice],
) -> Result[String?, String] {
  if action_obj.get("selectedOptionId") is Some(String(id)) {
    for c in choices {
      if c.id == id {
        return Ok(Some(id))
      }
    }
    return Err("unknown selectedOptionId: \{id}")
  }
  for c in choices {
    if c.is_approve == approved {
      return Ok(Some(c.id))
    }
  }
  Ok(None)
}

///|
async fn AhpHost::handle_tool_call_confirmed(
  self : AhpHost,
  chat : ChatRecord,
  action_obj : Map[String, Json],
  raw_action : Json,
  origin : @ahp.ActionOrigin,
) -> Unit {
  guard chat.active_ctx is Some(ctx) else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="no active turn awaiting tool confirmation",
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
  guard ctx.pending_approvals.get(tool_call_id) is Some(pending) else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="permission request is not pending",
    )
    return
  }
  if action_obj.get("turnId") is Some(String(tid)) && tid != ctx.turn_id {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="turnId does not match pending permission request",
    )
    return
  }

  let approved = action_obj.get("approved") is Some(True)
  let selected_id = match
    resolve_selected_choice_id(action_obj, approved, pending.choices) {
    Ok(id) => id
    Err(reason) => {
      self.broadcast_action(
        chat.resource,
        raw_action,
        origin~,
        rejection_reason=reason,
      )
      return
    }
  }

  ctx.pending_approvals.remove(tool_call_id)
  if approved {
    ctx.running_tools.insert(tool_call_id)
  }
  self.apply_and_broadcast_action(chat.resource, raw_action, origin~)
  self.sync_chat_summary(chat)

  let outcome = if approved {
    ApprovalOutcome::Approved(selected_id)
  } else {
    ApprovalOutcome::Denied(selected_id)
  }
  let _ = pending.reply.try_put(outcome)
}

///|
async fn AhpHost::handle_dispatch_action(
  self : AhpHost,
  group : @async.TaskGroup[Unit],
  client : ConnectedClient,
  params : Json?,
) -> Unit {
  guard params is Some(Object(obj)) else { return }
  guard obj.get("channel") is Some(String(channel)) else { return }
  guard obj.get("action") is Some(Object(action_obj) as raw_action) else {
    return
  }
  guard action_obj.get("type") is Some(String(action_type)) else { return }
  let client_seq : Int64 = match obj.get("clientSeq") {
    Some(Number(n, ..)) => n.to_int64()
    _ => 0L
  }
  let origin = @ahp.ActionOrigin::{ client_id: client.client_id, client_seq }

  if channel == @ahp.root_channel {
    match action_type {
      "root/configChanged" =>
        self.apply_and_broadcast_action(channel, raw_action, origin~)
      _ =>
        self.broadcast_action(
          channel,
          raw_action,
          origin~,
          rejection_reason="unsupported root action: \{action_type}",
        )
    }
    return
  }

  if self.sessions.get(channel) is Some(session) {
    match action_type {
      "session/activeClientSet"
      | "session/isReadChanged"
      | "session/isArchivedChanged" =>
        self.apply_and_broadcast_action(channel, raw_action, origin~)
      "session/configChanged" => {
        self.apply_and_broadcast_action(channel, raw_action, origin~)
        if action_obj.get("config") is Some(Object(cfg_obj)) &&
          self.hooks.on_session_config_changed is Some(cfg_hook) {
          for chat_summary in session.state.chats {
            cfg_hook(session.resource, chat_summary.resource, cfg_obj)
          }
        }
      }
      "session/titleChanged" => {
        session.modified_at = now_iso()
        self.apply_and_broadcast_action(channel, raw_action, origin~)
        self.broadcast(
          @ahp.root_channel,
          "root/sessionSummaryChanged",
          Json::object({
            "channel": Json::string(@ahp.root_channel),
            "session": Json::string(session.resource),
            "changes": Json::object({
              "title": Json::string(session.state.title),
              "modifiedAt": Json::string(session.modified_at),
            }),
          }),
        )
      }
      _ =>
        self.broadcast_action(
          channel,
          raw_action,
          origin~,
          rejection_reason="unsupported session action: \{action_type}",
        )
    }
    return
  }

  if self.chats.get(channel) is Some(chat) {
    match action_type {
      "chat/turnStarted" =>
        self.handle_chat_turn_started(
          group, chat, action_obj, raw_action, origin,
        )
      "chat/turnCancelled" =>
        self.handle_chat_turn_cancelled(chat, action_obj, raw_action, origin)
      "chat/toolCallConfirmed" =>
        self.handle_tool_call_confirmed(chat, action_obj, raw_action, origin)
      "chat/draftChanged" =>
        self.broadcast_action(channel, raw_action, origin~)
      "chat/isReadChanged" => {
        self.apply_and_broadcast_action(channel, raw_action, origin~)
        self.sync_chat_summary(chat)
      }
      "chat/configChanged" => {
        self.apply_and_broadcast_action(channel, raw_action, origin~)
        if action_obj.get("config") is Some(Object(cfg_obj)) &&
          self.hooks.on_session_config_changed is Some(cfg_hook) {
          cfg_hook(chat.session_resource, chat.resource, cfg_obj)
        }
      }
      _ =>
        self.broadcast_action(
          channel,
          raw_action,
          origin~,
          rejection_reason="unsupported chat action: \{action_type}",
        )
    }
    return
  }

  self.broadcast_action(
    channel,
    raw_action,
    origin~,
    rejection_reason="unknown channel: \{channel}",
  )
}
