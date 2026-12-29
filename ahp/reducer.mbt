///|
/// 纯函数 AHP 状态机 Reducer（`ahp-root://` 与 `ahp-session:` 频道）。
///
/// 对话频道 `ahp-chat:` 的 Reducer 拆分在同包的 `reducer_chat.mbt` 中。
/// 所有 Reducer 均无副作用、不原地修改入参状态对象（类似 Rust 中返回新结构体的纯函数），
/// 保证实时广播的 `action` 流与断线重连拉取的 `Snapshot` 完全一致。

///|
fn json_str(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn json_int(obj : Map[String, Json], key : String) -> Int? {
  match obj.get(key) {
    Some(Number(n, ..)) => Some(n.to_int())
    _ => None
  }
}

///|
fn json_int64(obj : Map[String, Json], key : String) -> Int64? {
  match obj.get(key) {
    Some(Number(n, ..)) => Some(n.to_int64())
    _ => None
  }
}

///|
fn json_bool(obj : Map[String, Json], key : String) -> Bool? {
  match obj.get(key) {
    Some(True) => Some(true)
    Some(False) => Some(false)
    _ => None
  }
}

///|
fn parse_agent_list(json : Json?) -> Array[AgentInfo]? {
  guard json is Some(Array(items)) else { return None }
  let out : Array[AgentInfo] = []
  for item in items {
    guard item is Object(obj) else { continue }
    guard json_str(obj, "provider") is Some(provider) else { continue }
    let models : Array[SessionModelInfo] = []
    if obj.get("models") is Some(Array(m_items)) {
      for m in m_items {
        guard m is Object(m_obj) else { continue }
        guard json_str(m_obj, "id") is Some(id) else { continue }
        models.push(SessionModelInfo::{
          id,
          provider: json_str(m_obj, "provider").unwrap_or(provider),
          name: json_str(m_obj, "name").unwrap_or(id),
          max_context_window: json_int64(m_obj, "maxContextWindow"),
        })
      }
    }
    out.push(AgentInfo::{
      provider,
      display_name: json_str(obj, "displayName").unwrap_or(provider),
      description: json_str(obj, "description").unwrap_or(""),
      models,
    })
  }
  Some(out)
}

///|
/// 根频道纯 Reducer（`ahp-root://`）。
pub fn reduce_root(state : RootState, action : Json) -> RootState {
  guard action is Object(obj) else { return state }
  guard json_str(obj, "type") is Some(kind) else { return state }
  match kind {
    "root/agentsChanged" =>
      match parse_agent_list(obj.get("agents")) {
        Some(agents) =>
          RootState::{ agents, active_sessions: state.active_sessions }
        None => state
      }
    "root/activeSessionsChanged" =>
      match json_int(obj, "activeSessions") {
        Some(active_sessions) =>
          RootState::{ agents: state.agents.copy(), active_sessions }
        None => state
      }
    _ => state
  }
}

///|
/// 浅拷贝 `SessionState` 中的可变数组字段，供纯函数安全派生新状态（避免原状态被意外共享修改）。
fn clone_session(state : SessionState) -> SessionState {
  SessionState::{
    ..state,
    active_clients: state.active_clients.copy(),
    chats: state.chats.copy(),
  }
}

///|
fn merge_session_config(current : Json, patch : Map[String, Json]) -> Json {
  let merged : Map[String, Json] = Map([])
  if current is Object(existing) {
    for k, v in existing {
      merged[k] = v
    }
  }
  for k, v in patch {
    merged[k] = v
  }
  Json::object(merged)
}

///|
fn reduce_session_chat_updated(
  state : SessionState,
  obj : Map[String, Json],
) -> SessionState {
  guard json_str(obj, "chat") is Some(chat_uri) else { return state }
  guard obj.get("changes") is Some(Object(changes)) else { return state }
  let next_chats : Array[ChatSummary] = state.chats.map(c => {
    if c.resource != chat_uri {
      c
    } else {
      ChatSummary::{
        resource: c.resource,
        title: json_str(changes, "title").unwrap_or(c.title),
        status: json_int(changes, "status").unwrap_or(c.status),
        modified_at: json_str(changes, "modifiedAt").unwrap_or(c.modified_at),
        working_directories: c.working_directories,
      }
    }
  })
  SessionState::{ ..clone_session(state), chats: next_chats }
}

///|
/// 会话频道纯 Reducer（`ahp-session:`）。
pub fn reduce_session(state : SessionState, action : Json) -> SessionState {
  guard action is Object(obj) else { return state }
  guard json_str(obj, "type") is Some(kind) else { return state }
  match kind {
    "session/ready" =>
      SessionState::{ ..clone_session(state), lifecycle: SessionLifecycle::Ready }
    "session/creationFailed" =>
      SessionState::{
        ..clone_session(state),
        lifecycle: SessionLifecycle::Failed,
      }
    "session/titleChanged" =>
      match json_str(obj, "title") {
        Some(title) => SessionState::{ ..clone_session(state), title }
        None => state
      }
    "session/isReadChanged" =>
      match json_bool(obj, "isRead") {
        Some(is_read) =>
          SessionState::{
            ..clone_session(state),
            status: with_status_flag(state.status, status_is_read, is_read),
          }
        None => state
      }
    "session/isArchivedChanged" =>
      match json_bool(obj, "isArchived") {
        Some(is_archived) =>
          SessionState::{
            ..clone_session(state),
            status: with_status_flag(
              state.status,
              status_is_archived,
              is_archived,
            ),
          }
        None => state
      }
    "session/activeClientSet" =>
      match obj.get("activeClient") {
        Some(Object(_) as active_client) =>
          SessionState::{
            ..clone_session(state),
            active_clients: [active_client],
          }
        _ => state
      }
    "session/configChanged" =>
      match obj.get("config") {
        Some(Object(patch)) =>
          SessionState::{
            ..clone_session(state),
            config_values: merge_session_config(state.config_values, patch),
          }
        _ => state
      }
    "session/chatUpdated" => reduce_session_chat_updated(state, obj)
    _ => state
  }
}
