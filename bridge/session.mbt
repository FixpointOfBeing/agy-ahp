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
/// 处理 `createSession`：创建内存会话与默认 `ahp-chat:` 频道，并广播根频道变更与 `root/sessionAdded`。
async fn AhpHost::handle_create_session(
  self : AhpHost,
  params : Json?,
) -> Json {
  let obj = require_object(params, "createSession")
  let resource = require_string(obj, "channel")
  if !resource.has_prefix("ahp-session:") {
    @rpc.invalid_params_error("session channel must start with 'ahp-session:'")
  }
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

  let requested_dirs = optional_string_array(obj, "workingDirectories")
  let working_directories : Array[String]? = if requested_dirs.length() > 0 {
    Some([requested_dirs[0]])
  } else {
    match self.default_directory {
      Some(dir) => Some([dir])
      None => None
    }
  }

  let config_values : Json = match obj.get("config") {
    Some(Object(_) as cfg) => cfg
    None | Some(Null) => Json::object({})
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
  }

  let session_state = @ahp.SessionState::{
    provider: agent.provider,
    title: agent.display_name,
    status: @ahp.status_idle,
    lifecycle: @ahp.SessionLifecycle::Ready,
    active_clients,
    chats: [chat_state.to_summary()],
    default_chat: chat_resource,
    working_directories,
    config_values,
  }
  let session_record = SessionRecord::{
    resource,
    created_at: now,
    modified_at: now,
    state: session_state,
  }

  self.sessions[resource] = session_record
  self.chats[chat_resource] = chat_record
  self.root_state.active_sessions = self.sessions.length()

  self.broadcast_action(
    @ahp.root_channel,
    @ahp.action_root_active_sessions_changed(self.root_state.active_sessions),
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
/// 处理 `disposeSession`：清理会话及其关联 Chat，广播 `root/activeSessionsChanged` 与 `root/sessionRemoved`。
async fn AhpHost::handle_dispose_session(
  self : AhpHost,
  params : Json?,
) -> Json {
  let obj = require_object(params, "disposeSession")
  let resource = require_string(obj, "channel")
  guard self.sessions.get(resource) is Some(session) else {
    @rpc.session_not_found_error(resource)
  }

  for chat in session.state.chats {
    self.chats.remove(chat.resource)
  }
  self.sessions.remove(resource)
  self.root_state.active_sessions = self.sessions.length()

  self.broadcast_action(
    @ahp.root_channel,
    @ahp.action_root_active_sessions_changed(self.root_state.active_sessions),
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
