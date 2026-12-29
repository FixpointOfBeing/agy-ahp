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
    config_values: None,
  }
  let chat_record = ChatRecord::{
    resource: chat_resource,
    session_resource: resource,
    state: chat_state,
    active_ctx: None,
  }

  if self.hooks.on_session_created is Some(create_hook) {
    let spawn_group = match self.bg_group {
      Some(g) => g
      None => conn_group
    }
    create_hook(
      spawn_group, self, resource, chat_resource, working_directories, client_config,
    )
  }

  let initial_config = self.merge_initial_session_config(client_config)
  if initial_config is Object(cfg_map) && cfg_map.length() > 0 {
    chat_record.state = @ahp.ChatState::{
      ..chat_record.state,
      config_values: Some(initial_config),
    }
  }

  let session_state = @ahp.SessionState::{
    provider: agent.provider,
    title: agent.display_name,
    status: @ahp.status_idle,
    lifecycle: @ahp.SessionLifecycle::Ready,
    active_clients,
    chats: [chat_record.state.to_summary()],
    default_chat: chat_resource,
    working_directories,
    config_schema: self.session_config_schema,
    config_values: initial_config,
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
      if chat_rec.active_ctx is Some(ctx) {
        ctx.cancel_all_approvals()
        chat_rec.active_ctx = None
      }
      if self.hooks.on_chat_disposed is Some(dispose_hook) {
        dispose_hook(chat_rec.resource)
      }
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
