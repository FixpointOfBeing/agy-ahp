///|
/// 单条已连接客户端的状态（挂在 `AhpHost.clients` 中用于频道广播）。
priv struct ConnectedClient {
  endpoint : @rpc.Endpoint
  mut initialized : Bool
  mut client_id : String
  subscriptions : Set[String]
}

///|
/// 内存中的会话记录（对应一条 `ahp-session:` 频道）。
priv struct SessionRecord {
  resource : String
  created_at : String
  mut modified_at : String
  state : @ahp.SessionState
}

///|
/// 内存中的对话记录（对应一条 `ahp-chat:` 频道）。
priv struct ChatRecord {
  resource : String
  session_resource : String
  state : @ahp.ChatState
}

///|
/// AHP 状态宿主（当前 M2 为内存态 Mock Host，维护根/会话/对话状态并支持多客户端广播）。
pub struct AhpHost {
  priv mut server_seq : Int64
  priv server_info : @ahp.ServerInfo
  priv root_state : @ahp.RootState
  priv default_directory : String?
  priv path_style : String?
  priv mock_chunk_delay_ms : Int
  priv mut next_conn_id : Int
  priv mut next_chat_seq : Int
  priv mut next_part_seq : Int
  priv clients : Map[Int, ConnectedClient]
  priv sessions : Map[String, SessionRecord]
  priv chats : Map[String, ChatRecord]
}

///|
/// 创建一个包含单个 Mock Agent（Antigravity）的 `AhpHost`，用于 M1/M2 垂直切片联调。
pub fn AhpHost::new_mock(
  default_directory? : String,
  server_version~ : String = "0.1.0",
  mock_chunk_delay_ms~ : Int = 40,
) -> AhpHost {
  let mock_model = @ahp.SessionModelInfo::{
    id: "mock-default",
    provider: "antigravity",
    name: "Antigravity Default (Mock)",
  }
  let mock_agent = @ahp.AgentInfo::{
    provider: "antigravity",
    display_name: "Antigravity (Mock)",
    description: "Google Antigravity ACP bridge (M2 mock host)",
    models: [mock_model],
  }
  let root_state = @ahp.RootState::{
    agents: [mock_agent],
    active_sessions: 0,
  }
  AhpHost::{
    server_seq: 0,
    server_info: @ahp.ServerInfo::{ name: "agy-ahp", version: server_version },
    root_state,
    default_directory,
    path_style: Some("posix"),
    mock_chunk_delay_ms,
    next_conn_id: 1,
    next_chat_seq: 1,
    next_part_seq: 1,
    clients: {},
    sessions: {},
    chats: {},
  }
}

///|
/// 返回当前全局单调递增序列号 `serverSeq`（供 `/healthz` 和快照使用）。
pub fn AhpHost::server_seq(self : AhpHost) -> Int64 {
  self.server_seq
}

///|
fn now_ms() -> Int64 {
  @env.now().reinterpret_as_int64()
}

///|
fn now_iso() -> String {
  @ahp.format_iso8601_utc(now_ms())
}

///|
fn AhpHost::bump_seq(self : AhpHost) -> Int64 {
  self.server_seq += 1
  self.server_seq
}

///|
/// 生成 `ahp-root://` 的当前状态快照。
pub fn AhpHost::root_snapshot(self : AhpHost) -> @ahp.Snapshot {
  @ahp.Snapshot::{
    resource: @ahp.root_channel,
    state: self.root_state.to_json(),
    from_seq: self.server_seq,
  }
}

///|
/// 按频道 URI 查找快照（支持 `ahp-root://`、`ahp-session:`、`ahp-chat:`）。
pub fn AhpHost::snapshot_for(self : AhpHost, channel : String) -> @ahp.Snapshot? {
  if channel == @ahp.root_channel {
    return Some(self.root_snapshot())
  }
  if self.sessions.get(channel) is Some(session) {
    return Some(@ahp.Snapshot::{
      resource: session.resource,
      state: session.state.to_json(),
      from_seq: self.server_seq,
    })
  }
  if self.chats.get(channel) is Some(chat) {
    return Some(@ahp.Snapshot::{
      resource: chat.resource,
      state: chat.state.to_json(),
      from_seq: self.server_seq,
    })
  }
  None
}

///|
/// 构造 `listSessions` 与 `root/sessionAdded` 使用的 `SessionSummary`。
fn session_to_summary(session : SessionRecord) -> @ahp.SessionSummary {
  @ahp.SessionSummary::{
    resource: session.resource,
    provider: session.state.provider,
    title: session.state.title,
    status: session.state.status,
    created_at: session.created_at,
    modified_at: session.modified_at,
    working_directories: session.state.working_directories,
    chats: session.state.chats,
    default_chat: session.state.default_chat,
  }
}

///|
/// 向所有已初始化且订阅了 `channel` 的客户端广播一条 JSON-RPC 通知。
async fn AhpHost::broadcast(
  self : AhpHost,
  channel : String,
  meth : String,
  params : Json,
) -> Unit {
  let targets : Array[@rpc.Endpoint] = []
  for _, client in self.clients {
    if client.initialized && client.subscriptions.contains(channel) {
      targets.push(client.endpoint)
    }
  }
  for ep in targets {
    ep.notify(meth, params~) catch {
      // 单条断开中的连接写失败不影响其余订阅者
      err => if @async.is_being_cancelled() { raise err }
    }
  }
}

///|
/// 分配一个新的 `serverSeq` 并将动作包装为 `ActionEnvelope` 广播到 `action` 通知。
async fn AhpHost::broadcast_action(
  self : AhpHost,
  channel : String,
  action : Json,
  origin? : @ahp.ActionOrigin,
  rejection_reason? : String,
) -> Unit {
  let seq = self.bump_seq()
  let envelope = @ahp.ActionEnvelope::{
    channel,
    action,
    server_seq: seq,
    origin,
    rejection_reason,
  }
  self.broadcast(channel, "action", envelope.to_json())
}

///|
/// 同步 Chat 摘要到所属 Session 与根频道列表（发出 `session/chatUpdated` 与 `root/sessionSummaryChanged`）。
async fn AhpHost::sync_chat_summary(
  self : AhpHost,
  chat : ChatRecord,
) -> Unit {
  guard self.sessions.get(chat.session_resource) is Some(session) else { return }
  let summary = chat.state.to_summary()
  let mut updated = false
  for i = 0; i < session.state.chats.length(); i = i + 1 {
    if session.state.chats[i].resource == chat.resource {
      session.state.chats[i] = summary
      updated = true
      break
    }
  }
  if !updated {
    session.state.chats.push(summary)
  }

  let activity = chat.state.status & @ahp.status_activity_mask
  session.state.status = @ahp.with_activity_status(
    session.state.status,
    activity,
  )
  session.modified_at = chat.state.modified_at

  let chat_changes = Json::object({
    "title": Json::string(summary.title),
    "status": Json::number(summary.status.to_double()),
    "modifiedAt": Json::string(summary.modified_at),
  })
  self.broadcast_action(
    session.resource,
    @ahp.action_session_chat_updated(chat.resource, chat_changes),
  )

  let root_changes = Json::object({
    "title": Json::string(session.state.title),
    "status": Json::number(session.state.status.to_double()),
    "modifiedAt": Json::string(session.modified_at),
    "chats": Json::array(session.state.chats.map(c => c.to_json())),
  })
  self.broadcast(
    @ahp.root_channel,
    "root/sessionSummaryChanged",
    Json::object({
      "channel": Json::string(@ahp.root_channel),
      "session": Json::string(session.resource),
      "changes": root_changes,
    }),
  )
}
