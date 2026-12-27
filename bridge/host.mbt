///|
/// 对话执行后端配置：
/// - `Mock`：内存模拟流式回复（用于离线演示与单元测试）
/// - `AcpCommand`：外部 ACP v1 子进程（默认 `agy acp`，也支持任意兼容 ACP v1 的命令）
pub(all) enum BackendConfig {
  Mock(chunk_delay_ms~ : Int)
  AcpCommand(
    provider~ : String,
    display_name~ : String,
    description~ : String,
    command~ : String,
    args~ : Array[String],
    auth_method~ : String?,
  )
}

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
  mut state : @ahp.SessionState
}

///|
/// 内存中的对话记录（对应一条 `ahp-chat:` 频道）。
priv struct ChatRecord {
  resource : String
  session_resource : String
  mut state : @ahp.ChatState
  mut acp_session : AcpChatSession?
}

///|
/// AHP 状态宿主：管理根/会话/对话频道状态、全局单调 `serverSeq`、多客户端广播及底层执行后端。
pub struct AhpHost {
  priv mut server_seq : Int64
  priv server_info : @ahp.ServerInfo
  priv mut root_state : @ahp.RootState
  priv default_directory : String?
  priv path_style : String?
  priv backend : BackendConfig
  priv on_log : ((String) -> Unit)?
  priv mut bg_group : @async.TaskGroup[Unit]?
  priv acp_start_lock : @async.Mutex
  priv mut shared_acp : @acp.AcpClient?
  priv mut shared_acp_gen : Int
  priv acp_session_to_chat : Map[String, String]
  priv mut session_config_schema : Json
  priv mut session_config_defaults : Map[String, Json]
  priv mut next_conn_id : Int
  priv mut next_chat_seq : Int
  priv mut next_part_seq : Int
  priv clients : Map[Int, ConnectedClient]
  priv sessions : Map[String, SessionRecord]
  priv chats : Map[String, ChatRecord]
}

///|
fn AhpHost::from_backend(
  backend : BackendConfig,
  initial_agent : @ahp.AgentInfo,
  default_directory : String?,
  server_version : String,
  on_log : ((String) -> Unit)?,
) -> AhpHost {
  let root_state = @ahp.RootState::{
    agents: [initial_agent],
    active_sessions: 0,
  }
  AhpHost::{
    server_seq: 0,
    server_info: @ahp.ServerInfo::{ name: "agy-ahp", version: server_version },
    root_state,
    default_directory,
    path_style: Some("posix"),
    backend,
    on_log,
    bg_group: None,
    acp_start_lock: @async.Mutex::Mutex(),
    shared_acp: None,
    shared_acp_gen: 0,
    acp_session_to_chat: {},
    session_config_schema: Json::object({
      "type": Json::string("object"),
      "properties": Json::object({}),
    }),
    session_config_defaults: {},
    next_conn_id: 1,
    next_chat_seq: 1,
    next_part_seq: 1,
    clients: {},
    sessions: {},
    chats: {},
  }
}

///|
/// 创建一个对接真实 ACP v1 子进程（默认 `agy acp`）的 `AhpHost`。
pub fn AhpHost::new_acp(
  command~ : String = "agy",
  args~ : Array[String] = ["acp"],
  provider~ : String = "antigravity",
  display_name~ : String = "Antigravity",
  description~ : String = "Google Antigravity via ACP v1",
  auth_method? : String,
  default_directory? : String,
  server_version~ : String = "0.1.0",
  on_log? : (String) -> Unit,
) -> AhpHost {
  let initial_agent = @ahp.AgentInfo::{
    provider,
    display_name,
    description,
    models: [
      @ahp.SessionModelInfo::{
        id: "default",
        provider,
        name: "Agent Default",
      },
    ],
  }
  AhpHost::from_backend(
    BackendConfig::AcpCommand(
      provider~,
      display_name~,
      description~,
      command~,
      args~,
      auth_method~,
    ),
    initial_agent,
    default_directory,
    server_version,
    on_log,
  )
}

///|
/// 在宿主级结构化并发作用域中运行 `body`：
/// - 启动后台预热常驻 ACP 进程（提前完成 `spawn + initialize + authenticate` 省去首轮 ~6s 冷启动）
/// - 使 ACP 进程跨 WebSocket 重连存活，并在退出时统一优雅关闭
pub async fn AhpHost::with_background_group(
  self : AhpHost,
  body : async () -> Unit,
) -> Unit {
  @async.with_task_group(async fn(group) {
    self.bg_group = Some(group)
    defer {
      self.close_all_acp()
      self.bg_group = None
    }
    if self.backend is BackendConfig::AcpCommand(
        provider~,
        command~,
        args~,
        auth_method~,
        ..
      ) {
      group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
        self.prewarm_acp(group, provider, command, args, auth_method)
      })
    }
    body()
  })
}

///|
fn AhpHost::log(self : AhpHost, msg : String) -> Unit {
  if self.on_log is Some(cb) {
    cb(msg)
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
/// 通过纯 Reducer 将动作应用到对应频道状态树，并广播带单调 `serverSeq` 的 `ActionEnvelope`。
/// 保证「实时广播流」与「随时重新 subscribe 拉取的快照」完全一致。
async fn AhpHost::apply_and_broadcast_action(
  self : AhpHost,
  channel : String,
  action : Json,
  origin? : @ahp.ActionOrigin,
) -> Unit {
  if channel == @ahp.root_channel {
    self.root_state = @ahp.reduce_root(self.root_state, action)
  } else if self.sessions.get(channel) is Some(session) {
    session.state = @ahp.reduce_session(session.state, action)
  } else if self.chats.get(channel) is Some(chat) {
    chat.state = @ahp.reduce_chat(chat.state, action)
  }
  // MoonBit 语法注记：`origin?` 不是 Rust 的 `?` 错误提前返回，
  // 而是把 `origin : ActionOrigin?` 原样转发给下游的可选命名参数 `origin? : ActionOrigin`。
  self.broadcast_action(channel, action, origin?)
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
