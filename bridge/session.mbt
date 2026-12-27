///|
/// 会话生命周期管理（`reconnect` / `listSessions` / `createSession` / `disposeSession` / `fetchTurns`）。

///|
fn AhpHost::resolve_agent(
  self : AhpHost,
  provider_opt : String?,
) -> @ahp.AgentInfo raise @moonjrpc.Failed {
  match provider_opt {
    None =>
      if self.root_state.agents.length() > 0 {
        self.root_state.agents[0]
      } else {
        @rpc.provider_not_found_error("default")
      }
    Some(id) => {
      for agent in self.root_state.agents {
        if agent.provider == id {
          return agent
        }
      }
      @rpc.provider_not_found_error(id)
    }
  }
}

///|
/// 处理 `reconnect`：在内存态下使用快照模式恢复仍然存活的订阅，避免客户端断线重连时多绕一圈。
fn AhpHost::handle_reconnect(
  self : AhpHost,
  client : ConnectedClient,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "reconnect")
  require_root_channel(obj)
  let client_id = require_string(obj, "clientId")
  let requested = require_string_array(obj, "subscriptions")

  client.initialized = true
  client.client_id = client_id
  client.subscriptions.clear()

  let snapshots : Array[@ahp.Snapshot] = []
  for channel in requested {
    if self.snapshot_for(channel) is Some(snap) {
      client.subscriptions.insert(channel)
      snapshots.push(snap)
    }
  }
  Json::object({
    "type": Json::string("snapshot"),
    "snapshots": Json::array(snapshots.map(s => s.to_json())),
  })
}

///|
/// 处理 `listSessions`：返回当前所有活跃会话摘要。
fn AhpHost::handle_list_sessions(
  self : AhpHost,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "listSessions")
  require_root_channel(obj)
  let items : Array[Json] = []
  for _, session in self.sessions {
    items.push(session_to_summary(session).to_json())
  }
  Json::object({ "items": Json::array(items) })
}

///|
/// 校验会话频道 URI：VS Code 可能使用 `ahp-session:/<uuid>` 或 `<provider>:/<uuid>` 等方案，
/// 只要是合法 URI 且不与保留频道方案冲突即可接受。
fn validate_session_uri(uri : String) -> Unit raise @moonjrpc.Failed {
  guard uri.find(":") is Some(colon_idx) && colon_idx > 0 else {
    @rpc.invalid_params_error("session channel must be a valid URI: \{uri}")
  }
  if uri == @ahp.root_channel ||
    uri.has_prefix("ahp-chat:") ||
    uri.has_prefix("ahp-terminal:") ||
    uri.has_prefix("agenthost-terminal:") {
    @rpc.invalid_params_error(
      "session channel uses a reserved URI scheme: \{uri}",
    )
  }
}

///|
fn AhpHost::resolve_session_working_dirs(
  self : AhpHost,
  obj : Map[String, Json],
) -> Array[String]? raise @moonjrpc.Failed {
  let requested = optional_string_array(obj, "workingDirectories")
  if requested.length() > 0 {
    Some([requested[0]])
  } else {
    match self.default_directory {
      Some(dir) => Some([dir])
      None => None
    }
  }
}

///|
/// 若配置了真实 ACP 后端，为新建的 `ChatRecord` 绑定 ACP 会话，并将客户端非默认初始配置同步至 ACP。
async fn AhpHost::attach_acp_to_new_chat(
  self : AhpHost,
  conn_group : @async.TaskGroup[Unit],
  chat_record : ChatRecord,
  working_directories : Array[String]?,
  client_config : Map[String, Json],
) -> Unit {
  guard self.backend is BackendConfig::AcpCommand(
      provider~,
      command~,
      args~,
      auth_method~,
      ..
    ) else {
    return
  }
  let cwd = match working_directories {
    Some(dirs) if dirs.length() > 0 => file_uri_to_path(dirs[0])
    _ => @env.current_dir().unwrap_or(".")
  }
  let spawn_group = match self.bg_group {
    Some(g) => g
    None => conn_group
  }
  let acp_sess = self.start_acp_session(
    spawn_group,
    chat_record,
    provider,
    command,
    args,
    auth_method,
    cwd,
  ) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      @rpc.rpc_error(
        @rpc.internal_error,
        "failed to start ACP agent: \{format_bridge_error(err)}",
      )
    }
  }
  if client_config.length() > 0 {
    self.apply_acp_config_updates(acp_sess, client_config, skip_defaults=true)
  }
}

///|
fn AhpHost::merge_initial_session_config(
  self : AhpHost,
  client_config : Map[String, Json],
) -> Json {
  let merged : Map[String, Json] = Map([])
  for k, v in self.session_config_defaults {
    merged[k] = v
  }
  for k, v in client_config {
    merged[k] = v
  }
  Json::object(merged)
}

///|
/// 处理 `createSession`：创建会话与默认 `ahp-chat:` 频道；若是 ACP 后端则绑定共享 ACP 会话并同步配置。
async fn AhpHost::handle_create_session(
  self : AhpHost,
  conn_group : @async.TaskGroup[Unit],
  params : Json?,
) -> Json {
  let obj = require_object(params, "createSession")
  let resource = require_string(obj, "channel")
  validate_session_uri(resource)
  if self.sessions.contains(resource) {
    @rpc.rpc_error(
      @rpc.session_already_exists,
      "session already exists: \{resource}",
    )
  }

  let provider_opt : String? = match obj.get("provider") {
    None | Some(Null) => None
    Some(String(p)) => Some(p)
    Some(_) => @rpc.invalid_params_error("field 'provider' must be a string")
  }
  let agent = self.resolve_agent(provider_opt)
  let working_directories = self.resolve_session_working_dirs(obj)
  let client_config : Map[String, Json] = match obj.get("config") {
    Some(Object(cfg)) => cfg
    None | Some(Null) => Map([])
    Some(_) => @rpc.invalid_params_error("field 'config' must be an object")
  }
  let active_clients : Array[Json] = match obj.get("activeClient") {
    Some(Object(_) as ac) => [ac]
    None | Some(Null) => []
    Some(_) =>
      @rpc.invalid_params_error("field 'activeClient' must be an object")
  }

  let now = now_iso()
  let chat_resource = "ahp-chat:/chat-\{self.next_chat_seq}"
  self.next_chat_seq += 1
  let chat_state = @ahp.ChatState::{
    resource: chat_resource,
    title: "Chat",
    status: @ahp.status_idle,
    modified_at: now,
    working_directories,
    turns: [],
    active_turn: None,
  }
  let chat_record = ChatRecord::{
    resource: chat_resource,
    session_resource: resource,
    state: chat_state,
    acp_session: None,
  }

  self.attach_acp_to_new_chat(
    conn_group, chat_record, working_directories, client_config,
  )

  let session_state = @ahp.SessionState::{
    provider: agent.provider,
    title: agent.display_name,
    status: @ahp.status_idle,
    lifecycle: @ahp.SessionLifecycle::Ready,
    active_clients,
    chats: [chat_state.to_summary()],
    default_chat: chat_resource,
    working_directories,
    config_schema: self.session_config_schema,
    config_values: self.merge_initial_session_config(client_config),
  }
  let session_record = SessionRecord::{
    resource,
    created_at: now,
    modified_at: now,
    state: session_state,
  }

  self.sessions[resource] = session_record
  self.chats[chat_resource] = chat_record

  self.apply_and_broadcast_action(
    @ahp.root_channel,
    @ahp.action_root_active_sessions_changed(self.sessions.length()),
  )
  self.broadcast(
    @ahp.root_channel,
    "root/sessionAdded",
    Json::object({
      "channel": Json::string(@ahp.root_channel),
      "summary": session_to_summary(session_record).to_json(),
    }),
  )
  Json::null()
}

///|
/// 处理 `disposeSession`：关闭关联 ACP 会话、清理内存状态并广播移除通知。
async fn AhpHost::handle_dispose_session(
  self : AhpHost,
  params : Json?,
) -> Json {
  let obj = require_object(params, "disposeSession")
  let resource = require_string(obj, "channel")
  guard self.sessions.get(resource) is Some(session) else {
    @rpc.session_not_found_error(resource)
  }

  for chat_summary in session.state.chats {
    if self.chats.get(chat_summary.resource) is Some(chat_rec) {
      self.dispose_acp_chat(chat_rec)
    }
    self.chats.remove(chat_summary.resource)
  }
  self.sessions.remove(resource)

  self.apply_and_broadcast_action(
    @ahp.root_channel,
    @ahp.action_root_active_sessions_changed(self.sessions.length()),
  )
  self.broadcast(
    @ahp.root_channel,
    "root/sessionRemoved",
    Json::object({
      "channel": Json::string(@ahp.root_channel),
      "session": Json::string(resource),
    }),
  )
  Json::null()
}

///|
/// 处理 `fetchTurns`：内存态下所有历史 Turn 已全量在快照中，存在该 Chat 即返回空对象 `{}`。
fn AhpHost::handle_fetch_turns(
  self : AhpHost,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "fetchTurns")
  let channel = require_string(obj, "channel")
  if !self.chats.contains(channel) {
    @rpc.session_not_found_error(channel)
  }
  if obj.get("cursor") is Some(String(_)) {
    @rpc.invalid_params_error("no older turn page exists")
  }
  Json::object({})
}
