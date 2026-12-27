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
/// M2 模拟流式回复：依次发出 `chat/responsePart` → 多段 `chat/delta` → `chat/turnComplete`。
async fn AhpHost::stream_mock_reply(
  self : AhpHost,
  chat_uri : String,
  turn_id : String,
  user_text : String,
  started_ms : Int64,
) -> Unit {
  if !self.is_turn_active(chat_uri, turn_id) {
    return
  }

  let part_id = "part-\{self.next_part_seq}"
  self.next_part_seq += 1
  let part = @ahp.MarkdownPart::{ id: part_id, content: "" }

  guard self.chats.get(chat_uri) is Some(chat) else { return }
  guard chat.state.active_turn is Some(active) && active.id == turn_id else {
    return
  }
  active.response_parts.push(part)
  self.broadcast_action(
    chat_uri,
    @ahp.action_chat_response_part(turn_id, part),
  )

  let chunks : Array[String] = [
    "你好！这里是 **agy-ahp M2 Mock Host**。\n\n",
    "我已收到你的消息：\n> ",
    user_text,
    "\n\n这是一条通过 AHP 协议流式推送的模拟回复（`chat/responsePart` → `chat/delta` → `chat/turnComplete`）。",
  ]

  for chunk in chunks {
    if self.mock_chunk_delay_ms > 0 {
      @async.sleep(self.mock_chunk_delay_ms)
    }
    if !self.is_turn_active(chat_uri, turn_id) {
      return
    }
    part.content = part.content + chunk
    self.broadcast_action(
      chat_uri,
      @ahp.action_chat_delta(turn_id, part_id, chunk),
    )
  }

  if !self.is_turn_active(chat_uri, turn_id) {
    return
  }
  let elapsed = now_ms() - started_ms
  let duration = if elapsed < 0 { 0L } else { elapsed }
  guard self.chats.get(chat_uri) is Some(latest_chat) else { return }
  if finalize_active_turn(
      latest_chat,
      turn_id,
      @ahp.TurnState::Complete,
      duration,
    ) {
    self.broadcast_action(
      chat_uri,
      @ahp.action_chat_turn_complete(turn_id, duration),
    )
    self.sync_chat_summary(latest_chat)
  }
}

///|
/// 处理 `chat/turnStarted`：校验参数、写入 `activeTurn`、广播接受信封并启动后台流式 Mock 回复。
async fn AhpHost::handle_chat_turn_started(
  self : AhpHost,
  group : @async.TaskGroup[Unit],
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
  group.spawn_bg(allow_failure=true, async fn() {
    self.stream_mock_reply(chat_uri, turn_id, user_text, started_ms)
  })
}

///|
/// 处理 `chat/turnCancelled`：终止进行中的 Turn 并广播取消信封。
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
