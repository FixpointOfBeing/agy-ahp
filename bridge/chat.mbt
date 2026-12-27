///|
/// 截取用户首条消息作为简洁标题（最多 36 个字符，换行替换为空格）。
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
/// 判断指定 `turn_id` 是否仍是该 Chat 当前正在进行的 Turn（用于流式推送中途响应取消）。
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
/// 结束当前 `activeTurn` 并归档进 `turns`，重置状态为 `Idle`。
fn finalize_active_turn(
  chat : ChatRecord,
  turn_id : String,
  turn_state : @ahp.TurnState,
  duration : Int64,
) -> Bool {
  guard chat.state.active_turn is Some(active) && active.id == turn_id else {
    return false
  }
  let completed = @ahp.CompletedTurn::{
    id: active.id,
    started_at: active.started_at,
    duration: if duration < 0 { 0L } else { duration },
    message: active.message,
    response_parts: active.response_parts,
    state: turn_state,
  }
  chat.state.turns.push(completed)
  chat.state.active_turn = None
  chat.state.status = @ahp.with_activity_status(
    chat.state.status,
    @ahp.status_idle,
  )
  chat.state.modified_at = now_iso()
  true
}

///|
/// 从 `message.model.id` 中提取用户选择的模型 ID（若未指定则返回 `None`）。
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
/// 处理 `chat/turnStarted`：校验参数、写入 `activeTurn`、广播接受信封并启动 Mock 或真实 ACP 回复。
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
  guard action_obj.get("message") is Some(Object(msg_obj) as msg_json) else {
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

  chat.state.active_turn = Some(@ahp.ActiveTurn::{
    id: turn_id,
    started_at,
    message: msg_json,
    response_parts: [],
  })
  chat.state.status = @ahp.with_status_flag(
    @ahp.with_activity_status(chat.state.status, @ahp.status_in_progress),
    @ahp.status_is_read,
    false,
  )
  chat.state.modified_at = started_at

  // 首个 Turn 时用用户问题前 36 字作为会话/对话标题，方便侧边栏识别
  if chat.state.turns.length() == 0 {
    let short_title = derive_short_title(user_text)
    chat.state.title = short_title
    if self.sessions.get(chat.session_resource) is Some(session) {
      session.state.title = short_title
    }
  }

  self.broadcast_action(chat.resource, raw_action, origin~)
  self.sync_chat_summary(chat)

  let started_ms = now_ms()
  let chat_uri = chat.resource
  let spawn_group = match self.bg_group {
    Some(g) => g
    None => conn_group
  }

  match chat.acp_session {
    Some(acp_sess) => {
      let requested_model = extract_requested_model(msg_obj)
      spawn_group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
        self.run_acp_prompt(
          chat_uri, acp_sess, turn_id, user_text, requested_model, started_ms,
        )
      })
    }
    None => {
      let delay_ms = match self.backend {
        Mock(chunk_delay_ms~) => chunk_delay_ms
        AcpCommand(_) => 0
      }
      spawn_group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
        self.stream_mock_reply(
          chat_uri, turn_id, user_text, started_ms, delay_ms,
        )
      })
    }
  }
}

///|
/// 处理 `chat/turnCancelled`：终止进行中的 Turn、关闭挂起权限并通知底层 ACP 取消。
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
  let duration : Int64 = match action_obj.get("duration") {
    Some(Number(d, ..)) => d.to_int64()
    _ => 0L
  }
  if !finalize_active_turn(chat, turn_id, @ahp.TurnState::Cancelled, duration) {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="turn is not active",
    )
    return
  }
  self.broadcast_action(chat.resource, raw_action, origin~)
  self.sync_chat_summary(chat)

  if chat.acp_session is Some(acp_sess) {
    acp_sess.close_permissions()
    acp_sess.client.cancel(acp_sess.acp_session_id) catch {
      err => if @async.is_being_cancelled() { raise err }
    }
  }
}

///|
/// 处理客户端通过 `dispatchAction` 发起的乐观状态变更（显式 `match` 分发，不做黑盒注册）。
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
        self.broadcast_action(channel, raw_action, origin~)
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
      "session/activeClientSet" => {
        if action_obj.get("activeClient") is Some(Object(_) as active_client) {
          session.state.active_clients.clear()
          session.state.active_clients.push(active_client)
        }
        self.broadcast_action(channel, raw_action, origin~)
      }
      "session/isReadChanged" => {
        if action_obj.get("isRead") is Some(True) {
          session.state.status = @ahp.with_status_flag(
            session.state.status,
            @ahp.status_is_read,
            true,
          )
        } else if action_obj.get("isRead") is Some(False) {
          session.state.status = @ahp.with_status_flag(
            session.state.status,
            @ahp.status_is_read,
            false,
          )
        }
        self.broadcast_action(channel, raw_action, origin~)
      }
      "session/configChanged" =>
        self.broadcast_action(channel, raw_action, origin~)
      "session/titleChanged" => {
        if action_obj.get("title") is Some(String(title)) {
          session.state.title = title
          session.modified_at = now_iso()
        }
        self.broadcast_action(channel, raw_action, origin~)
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
        if action_obj.get("isRead") is Some(True) {
          chat.state.status = @ahp.with_status_flag(
            chat.state.status,
            @ahp.status_is_read,
            true,
          )
        } else if action_obj.get("isRead") is Some(False) {
          chat.state.status = @ahp.with_status_flag(
            chat.state.status,
            @ahp.status_is_read,
            false,
          )
        }
        self.broadcast_action(channel, raw_action, origin~)
        self.sync_chat_summary(chat)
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
