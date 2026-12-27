///|
/// Mock 后端全部逻辑（独立于真实 ACP 桥接，专供 `--mock` 离线演示与单元测试使用）。
/// 若后续不再需要内置 Mock，仅删除本文件并去掉 `BackendConfig::Mock` 分支即可。

///|
fn mock_agent_info() -> @ahp.AgentInfo {
  @ahp.AgentInfo::{
    provider: "antigravity",
    display_name: "Antigravity (Mock)",
    description: "Google Antigravity ACP bridge (Mock host)",
    models: [
      @ahp.SessionModelInfo::{
        id: "mock-default",
        provider: "antigravity",
        name: "Antigravity Default (Mock)",
      },
    ],
  }
}

///|
/// 创建一个包含单个 Mock Agent（Antigravity）的 `AhpHost`，用于离线演示与单元测试。
pub fn AhpHost::new_mock(
  default_directory? : String,
  server_version~ : String = "0.1.0",
  mock_chunk_delay_ms~ : Int = 40,
  on_log? : (String) -> Unit,
) -> AhpHost {
  AhpHost::from_backend(
    BackendConfig::Mock(chunk_delay_ms=mock_chunk_delay_ms),
    mock_agent_info(),
    default_directory,
    server_version,
    on_log,
  )
}

///|
/// 模拟流式回复：依次发出 `chat/responsePart` → 多段 `chat/delta` → `chat/turnComplete`。
async fn AhpHost::stream_mock_reply(
  self : AhpHost,
  chat_uri : String,
  turn_id : String,
  user_text : String,
  started_ms : Int64,
  chunk_delay_ms : Int,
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
  active.response_parts.push(@ahp.ResponsePart::Markdown(part))
  self.broadcast_action(
    chat_uri,
    @ahp.action_chat_response_part(turn_id, @ahp.ResponsePart::Markdown(part)),
  )

  let chunks : Array[String] = [
    "你好！这里是 **agy-ahp Mock Host**。\n\n",
    "我已收到你的消息：\n> ",
    user_text,
    "\n\n这是一条通过 AHP 协议流式推送的模拟回复（`chat/responsePart` → `chat/delta` → `chat/turnComplete`）。",
  ]

  for chunk in chunks {
    if chunk_delay_ms > 0 {
      @async.sleep(chunk_delay_ms)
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
