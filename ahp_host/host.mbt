///|
/// 传输无关的 AHP 1.2.0 服务端状态宿主（`AhpHost`）。
///
/// 负责协议握手、多客户端频道订阅、单调 `serverSeq` 分配、纯 Reducer 快照同步与工作区只读资源探查。
/// 任何自定义 Agent 只需通过 `AhpHost::from_turn_handler` 或 `AhpHost::new` 挂载回调即可对外提供 AHP 服务。

///|
/// 自定义 Agent 接入 `AhpHost` 的生命周期钩子集合。
/// - 简单无状态 Agent 只需使用 `AhpHost::from_turn_handler` 提供 `on_turn`；
/// - 复杂有状态后端（如常驻 ACP 子进程池）可按需提供会话创建/配置变更/取消/销毁钩子。
pub(all) struct AgentHooks {
  on_turn : async (TurnContext, TurnRequest) -> Unit
  on_background_start : (async (@async.TaskGroup[Unit], AhpHost) -> Unit)?
  on_background_stop : (() -> Unit)?
  on_session_created : (async (
    @async.TaskGroup[Unit],
    AhpHost,
    String,
    String,
    Array[String]?,
    Map[String, Json],
  ) -> Unit)?
  on_session_config_changed : (async (String, String, Map[String, Json]) -> Unit)?
  on_turn_cancelled : (async (String, String) -> Unit)?
  on_chat_disposed : (async (String) -> Unit)?
}

///|
priv struct ConnectedClient {
  endpoint : @rpc.Endpoint
  mut initialized : Bool
  mut client_id : String
  mut is_vscode : Bool
  subscriptions : Set[String]
}

///|
priv struct SessionRecord {
  resource : String
  created_at : String
  mut modified_at : String
  /// VS Code 预创建但尚未发送消息/重命名的草稿会话所属客户端 ID；物化后置为 `None`。
  mut draft_owner_client_id : String?
  mut state : @ahp.SessionState
}

///|
priv struct ChatRecord {
  resource : String
  session_resource : String
  mut state : @ahp.ChatState
  mut active_ctx : TurnContext?
}

///|
struct AhpHost {
  mut server_seq : Int64
  server_info : @ahp.ServerInfo
  mut root_state : @ahp.RootState
  default_directory : String?
  allowed_roots : Array[String]
  path_style : String?
  hooks : AgentHooks
  on_log : ((String) -> Unit)?
  mut bg_group : @async.TaskGroup[Unit]?
  mut session_config_schema : Json
  mut session_config_defaults : Map[String, Json]
  mut next_conn_id : Int32
  mut next_chat_seq : Int32
  mut next_part_seq : Int32
  clients : Map[Int32, ConnectedClient]
  sessions : Map[String, SessionRecord]
  chats : Map[String, ChatRecord]
  /// 正在异步执行 `on_session_created` 的会话（`session_resource -> creator_client_id`），用于防重复创建与取消竞态。
  creating_sessions : Map[String, String]
  /// 在 `on_session_created` 尚未完成前已被创建端 `disposeSession` 取消的会话集合。
  cancelled_creations : Set[String]
}

///|
#cfg(platform="windows")
fn default_path_style() -> String {
  "windows"
}

///|
#cfg(not(platform="windows"))
fn default_path_style() -> String {
  "posix"
}

///|
/// 使用完整 `AgentHooks` 创建 `AhpHost`。
/// `allowed_roots` 限制 `resourceResolve` / `resourceList` / `resourceRead` 允许访问的本地根目录列表；
/// 未传时默认仅允许 `default_directory`（防止越权读取宿主任意文件）。
pub fn AhpHost::new(
  agent : @ahp.AgentInfo,
  hooks : AgentHooks,
  default_directory? : String,
  allowed_roots? : Array[String],
  path_style~ : String = default_path_style(),
  server_name~ : String = "agy-ahp",
  server_version~ : String = "0.1.0",
  on_log? : (String) -> Unit,
) -> AhpHost {
  let roots : Array[String] = match allowed_roots {
    Some(r) => r.map(p => file_uri_to_path(p))
    None =>
      match default_directory {
        Some(dir) => [file_uri_to_path(dir)]
        None => []
      }
  }
  AhpHost::{
    server_seq: 0L,
    server_info: @ahp.ServerInfo::{
      name: server_name,
      version: server_version,
    },
    root_state: @ahp.RootState::{ agents: [agent], active_sessions: 0, },
    default_directory,
    allowed_roots: roots,
    path_style: Some(path_style),
    hooks,
    on_log,
    bg_group: None,
    session_config_schema: Json::object({
      "type": Json::string("object"),
      "properties": Json::object({}),
    }),
    session_config_defaults: {},
    next_conn_id: 1,
    next_chat_seq: 1,
    next_part_seq: 1,
    clients: Map([]),
    sessions: Map([]),
    chats: Map([]),
    creating_sessions: Map([]),
    cancelled_creations: Set([]),
  }
}

///|
/// 最简入口：只需提供一个 `async (TurnContext, TurnRequest) -> Unit` 函数即可创建完整的 `AhpHost`。
pub fn AhpHost::from_turn_handler(
  on_turn : async (TurnContext, TurnRequest) -> Unit,
  provider~ : String = "custom",
  display_name~ : String = "Custom MoonBit Agent",
  description~ : String = "Custom AHP Agent powered by MoonBit",
  models? : Array[@ahp.SessionModelInfo],
  default_directory? : String,
  allowed_roots? : Array[String],
  server_name~ : String = "agy-ahp",
  server_version~ : String = "0.1.0",
  on_log? : (String) -> Unit,
) -> AhpHost {
  let model_list = match models {
    Some(m) if m.length() > 0 => m
    _ =>
      [
        @ahp.SessionModelInfo::{
          id: "default",
          provider,
          name: "Default",
          max_context_window: None,
        },
      ]
  }
  let agent = @ahp.AgentInfo::{
    provider,
    display_name,
    description,
    models: model_list,
  }
  let hooks = AgentHooks::{
    on_turn,
    on_background_start: None,
    on_background_stop: None,
    on_session_created: None,
    on_session_config_changed: None,
    on_turn_cancelled: None,
    on_chat_disposed: None,
  }
  AhpHost::new(
    agent,
    hooks,
    default_directory?,
    allowed_roots?,
    server_name~,
    server_version~,
    on_log?,
  )
}

///|
/// 在宿主级结构化并发作用域中运行 `body`（供常驻子进程预热与跨连接后台任务挂载）。
/// - 若已在外部进入过 `with_background_group`，则直接复用当前作用域执行 `body()`（避免重复拉起后台任务）；
/// - `auto_start=true`（默认）：后台异步拉起 `on_background_start` 并立即进入 `body()`；
/// - `auto_start=false`：由调用方显式调用 `start_background()` 完成同步启动门控后再进入服务循环。
pub async fn AhpHost::with_background_group(
  self : AhpHost,
  auto_start~ : Bool = true,
  body : async () -> Unit,
) -> Unit {
  if self.bg_group is Some(_) {
    body()
    return
  }
  // `defer` 必须放在 `with_task_group` 外层：先等待后台任务组取消并退出读循环，再关闭底层子进程管道，
  // 避免在 Windows IOCP 下提前关闭管道导致测试或退出时死锁。
  defer {
    if self.hooks.on_background_stop is Some(stop_fn) {
      stop_fn()
    }
    self.bg_group = None
  }
  @async.with_task_group(async fn(group) {
    self.bg_group = Some(group)
    if auto_start && self.hooks.on_background_start is Some(start_fn) {
      group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
        start_fn(group, self)
      })
    }
    body()
  })
}

///|
/// 在当前 `with_background_group` 作用域内同步执行 `on_background_start` 钩子。
/// 适用于启动门控场景（例如等待外部 ACP 进程完成认证后再绑定对外端口）；若启动失败则直接向上抛错。
pub async fn AhpHost::start_background(self : AhpHost) -> Unit {
  if self.hooks.on_background_start is Some(start_fn) &&
    self.bg_group is Some(group) {
    start_fn(group, self)
  }
}

///|
pub fn AhpHost::log(self : AhpHost, msg : String) -> Unit {
  if self.on_log is Some(cb) {
    cb(msg)
  }
}

///|
pub fn AhpHost::default_directory(self : AhpHost) -> String? {
  self.default_directory
}

///|
pub fn AhpHost::server_seq(self : AhpHost) -> Int64 {
  self.server_seq
}

///|
/// 获取指定 `ahp-chat:` 频道当前进行中 Turn 的 `TurnContext`（供外部异步事件源如共享 ACP 读循环路由事件）。
pub fn AhpHost::active_turn_context(
  self : AhpHost,
  chat_channel : String,
) -> TurnContext? {
  match self.chats.get(chat_channel) {
    Some(chat) => chat.active_ctx
    None => None
  }
}

///|
/// 动态更新指定 `provider` 的可选模型列表，若发生变更则自动广播 `root/agentsChanged`。
pub async fn AhpHost::update_agent_models(
  self : AhpHost,
  provider : String,
  models : Array[@ahp.SessionModelInfo],
) -> Unit {
  if models.length() == 0 {
    return
  }
  let next_agents = self.root_state.agents.copy()
  let mut changed = false
  for i = 0; i < next_agents.length(); i = i + 1 {
    let agent = next_agents[i]
    if agent.provider == provider && agent.models != models {
      next_agents[i] = @ahp.AgentInfo::{ ..agent, models, }
      changed = true
      break
    }
  }
  if changed {
    self.apply_and_broadcast_action(
      @ahp.root_channel,
      @ahp.action_root_agents_changed(next_agents),
    )
  }
}

///|
/// 设置 `resolveSessionConfig` 与新建会话使用的配置表单 Schema 及默认值映射。
pub fn AhpHost::set_session_config_schema(
  self : AhpHost,
  schema : Json,
  defaults : Map[String, Json],
) -> Unit {
  self.session_config_schema = schema
  self.session_config_defaults = defaults
}

///|
pub fn AhpHost::session_config_defaults(self : AhpHost) -> Map[String, Json] {
  self.session_config_defaults
}

///|
fn AhpHost::materialized_session_count(self : AhpHost) -> Int32 {
  let mut count = 0
  for _, session in self.sessions {
    if session.draft_owner_client_id is None {
      count += 1
    }
  }
  count
}

///|
/// 更新指定 `chat_channel` 及其所属会话的标题并广播给所有订阅者。
pub async fn AhpHost::update_chat_and_session_title(
  self : AhpHost,
  chat_channel : String,
  title : String,
) -> Unit {
  guard self.chats.get(chat_channel) is Some(chat) else { return }
  chat.state.title = title
  if self.sessions.get(chat.session_resource) is Some(session) {
    session.modified_at = now_iso()
    self.apply_and_broadcast_action(
      session.resource,
      @ahp.action_session_title_changed(title),
    )
    let _ = refresh_session_summary_from_chat(session, chat)
    self.materialize_session(session)
  }
  self.sync_chat_summary(chat)
}

///|
/// 从服务端主动同步某条 `chat_channel` 所属会话的配置变更（如底层 Agent 主动切换了 `mode`）。
pub async fn AhpHost::notify_session_config_changed(
  self : AhpHost,
  chat_channel : String,
  config_patch : Json,
) -> Unit {
  guard self.chats.get(chat_channel) is Some(chat) else { return }
  if self.sessions.get(chat.session_resource) is Some(session) {
    self.apply_and_broadcast_action(
      session.resource,
      @ahp.action_session_config_changed(config_patch),
    )
  }
  self.apply_and_broadcast_action(
    chat.resource,
    @ahp.action_chat_config_changed(config_patch),
  )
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
fn AhpHost::alloc_part_id(self : AhpHost, prefix : String) -> String {
  let id = "\{prefix}-\{self.next_part_seq}"
  self.next_part_seq += 1
  id
}

///|
fn AhpHost::bump_seq(self : AhpHost) -> Int64 {
  self.server_seq += 1L
  self.server_seq
}

///|
pub fn AhpHost::root_snapshot(self : AhpHost) -> @ahp.Snapshot {
  @ahp.Snapshot::{
    resource: @ahp.root_channel,
    state: self.root_state.to_json(),
    from_seq: self.server_seq,
  }
}

///|
pub fn AhpHost::snapshot_for(
  self : AhpHost,
  channel : String,
) -> @ahp.Snapshot? {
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
async fn send_to_targets(
  targets : Array[@rpc.Endpoint],
  meth : String,
  params : Json,
) -> Unit {
  // 为单个订阅者的 notify 设置 2s 超时，防止单个卡死的慢连接拖垮全局广播与流式输出
  for ep in targets {
    let _ = @async.with_timeout_opt(2000, async fn() {
      ep.notify(meth, params~)
    }) catch {
      err => {
        if @async.is_being_cancelled() {
          raise err
        }
        None
      }
    }
  }
}

///|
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
  send_to_targets(targets, meth, params)
}

///|
async fn AhpHost::notify_client(
  self : AhpHost,
  target_client_id : String,
  channel : String,
  meth : String,
  params : Json,
) -> Unit {
  let targets : Array[@rpc.Endpoint] = []
  for _, client in self.clients {
    if client.initialized &&
      client.client_id == target_client_id &&
      client.subscriptions.contains(channel) {
      targets.push(client.endpoint)
    }
  }
  send_to_targets(targets, meth, params)
}

///|
async fn AhpHost::broadcast_except_client(
  self : AhpHost,
  excluded_client_id : String,
  channel : String,
  meth : String,
  params : Json,
) -> Unit {
  let targets : Array[@rpc.Endpoint] = []
  for _, client in self.clients {
    if client.initialized &&
      client.client_id != excluded_client_id &&
      client.subscriptions.contains(channel) {
      targets.push(client.endpoint)
    }
  }
  send_to_targets(targets, meth, params)
}

///|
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
/// 通过纯 Reducer 更新对应频道内存状态树，并广播带单调 `serverSeq` 的 `ActionEnvelope`。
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
  self.broadcast_action(channel, action, origin?)
}

///|
fn refresh_session_summary_from_chat(
  session : SessionRecord,
  chat : ChatRecord,
) -> @ahp.ChatSummary {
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
  summary
}

///|
/// 将 VS Code 预创建草稿会话物化为正式共享会话，并向其他窗口补发 `root/sessionAdded`。
async fn AhpHost::materialize_session(
  self : AhpHost,
  session : SessionRecord,
) -> Unit {
  guard session.draft_owner_client_id is Some(owner_id) else { return }
  session.draft_owner_client_id = None
  self.apply_and_broadcast_action(
    @ahp.root_channel,
    @ahp.action_root_active_sessions_changed(self.materialized_session_count()),
  )
  self.broadcast_except_client(
    owner_id,
    @ahp.root_channel,
    "root/sessionAdded",
    Json::object({
      "channel": Json::string(@ahp.root_channel),
      "summary": session_to_summary(session).to_json(),
    }),
  )
}

///|
async fn AhpHost::publish_root_session_summary(
  self : AhpHost,
  session : SessionRecord,
  changes : Json,
) -> Unit {
  let payload = Json::object({
    "channel": Json::string(@ahp.root_channel),
    "session": Json::string(session.resource),
    "changes": changes,
  })
  match session.draft_owner_client_id {
    Some(owner_id) =>
      self.notify_client(
        owner_id, @ahp.root_channel, "root/sessionSummaryChanged", payload,
      )
    None =>
      self.broadcast(@ahp.root_channel, "root/sessionSummaryChanged", payload)
  }
}

///|
async fn AhpHost::sync_chat_summary(self : AhpHost, chat : ChatRecord) -> Unit {
  guard self.sessions.get(chat.session_resource) is Some(session) else {
    return
  }
  let summary = refresh_session_summary_from_chat(session, chat)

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
  self.publish_root_session_summary(session, root_changes)
}
