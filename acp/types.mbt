///|
/// ACP v1 协议解析或返回结构异常。
#derive(Eq, Debug)
pub suberror AcpError {
  ProtocolError(String)
}

///|
/// ACP Agent 身份信息（来自 `initialize` 返回的 `agentInfo`）。
#derive(Eq, Debug)
pub(all) struct AgentInfo {
  name : String
  version : String?
}

///|
/// ACP 声明的认证方式（来自 `initialize` 返回的 `authMethods`）。
#derive(Eq, Debug)
pub(all) struct AuthMethod {
  id : String
  name : String
}

///|
/// ACP `initialize` 返回结果。
#derive(Eq, Debug)
pub(all) struct InitializeResult {
  protocol_version : Int
  agent_info : AgentInfo?
  auth_methods : Array[AuthMethod]
  load_session : Bool
}

///|
/// ACP `configOptions[].options[]` 的单个可选值。
#derive(Eq, Debug)
pub(all) struct ConfigOptionValue {
  value : String
  name : String
  description : String?
}

///|
/// ACP `configOptions[]` 的单个配置项（如 `model`、`thought_level`、`mode`）。
#derive(Eq, Debug)
pub(all) struct ConfigOption {
  id : String
  name : String
  category : String?
  kind : String
  current_value : String
  options : Array[ConfigOptionValue]
}

///|
/// ACP 旧式 `models.availableModels[]` 项（部分 Agent 仍通过旧字段暴露模型列表）。
#derive(Eq, Debug)
pub(all) struct ModelOption {
  id : String
  name : String
}

///|
/// ACP 旧式 `modes.availableModes[]` 项。
#derive(Eq, Debug)
pub(all) struct ModeOption {
  id : String
  name : String
  description : String?
}

///|
/// ACP `session/new` 返回结果（同时兼容 `configOptions` 与旧式 `models` / `modes`）。
#derive(Eq, Debug)
pub(all) struct NewSessionResult {
  session_id : String
  config_options : Array[ConfigOption]
  models : Array[ModelOption]
  current_model_id : String?
  modes : Array[ModeOption]
  current_mode_id : String?
}

///|
/// ACP `session/request_permission` 提供的单个审批选项。
#derive(Eq, Debug)
pub(all) struct PermissionOption {
  option_id : String
  name : String
  kind : String
}

///|
/// ACP 服务端反向发来的工具权限审批请求（`session/request_permission`）。
#derive(Eq, Debug)
pub(all) struct PermissionRequest {
  session_id : String
  tool_call_id : String
  title : String
  tool_name : String?
  raw_input : Json?
  options : Array[PermissionOption]
}

///|
/// 客户端对 `session/request_permission` 的审批结果。
#derive(Eq, Debug)
pub(all) enum PermissionOutcome {
  Selected(String)
  Cancelled
}

///|
pub fn PermissionOutcome::to_json(self : PermissionOutcome) -> Json {
  match self {
    Selected(option_id) =>
      Json::object({
        "outcome": Json::object({
          "outcome": Json::string("selected"),
          "optionId": Json::string(option_id),
        }),
      })
    Cancelled =>
      Json::object({
        "outcome": Json::object({ "outcome": Json::string("cancelled") }),
      })
  }
}

///|
/// ACP `tool_call` 与 `tool_call_update` 事件载荷。
#derive(Eq, Debug)
pub(all) struct ToolCallEvent {
  tool_call_id : String
  title : String?
  tool_name : String?
  status : String?
  raw_input : Json?
  raw_output : Json?
}

///|
/// ACP `usage_update` 事件载荷（同时兼容 context `used`/`size` 与 `turnUsage`）。
#derive(Eq, Debug)
pub(all) struct UsageEvent {
  used : Int64?
  size : Int64?
  input_tokens : Int64?
  output_tokens : Int64?
}

///|
/// ACP `session/update` 通知的联合类型（对应 Rust 的 tagged enum）。
#derive(Eq, Debug)
pub(all) enum SessionUpdate {
  AgentMessageChunk(String)
  AgentThoughtChunk(String)
  ToolCall(ToolCallEvent)
  ToolCallUpdate(ToolCallEvent)
  UsageUpdate(UsageEvent)
  SessionInfoUpdate(String?)
  ConfigOptionUpdate(Array[ConfigOption])
  CurrentModeUpdate(String)
  Other(String, Json)
}

///|
/// 完整的一条 ACP `session/update` 通知。
#derive(Eq, Debug)
pub(all) struct SessionNotification {
  session_id : String
  update : SessionUpdate
}

///|
fn get_string(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn get_int64(obj : Map[String, Json], key : String) -> Int64? {
  match obj.get(key) {
    Some(Number(n, ..)) => Some(n.to_int64())
    _ => None
  }
}

///|
fn parse_config_options(json : Json?) -> Array[ConfigOption] {
  let out : Array[ConfigOption] = []
  guard json is Some(Array(items)) else { return out }
  for item in items {
    guard item is Object(obj) else { continue }
    guard get_string(obj, "id") is Some(id) else { continue }
    let name = get_string(obj, "name").unwrap_or(id)
    let category = get_string(obj, "category")
    let kind = get_string(obj, "type").unwrap_or("select")
    let current_value = match obj.get("currentValue") {
      Some(String(s)) => s
      Some(True) => "true"
      Some(False) => "false"
      _ => ""
    }
    let values : Array[ConfigOptionValue] = []
    if obj.get("options") is Some(Array(opt_items)) {
      for opt in opt_items {
        guard opt is Object(opt_obj) else { continue }
        guard get_string(opt_obj, "value") is Some(val) else { continue }
        values.push(ConfigOptionValue::{
          value: val,
          name: get_string(opt_obj, "name").unwrap_or(val),
          description: get_string(opt_obj, "description"),
        })
      }
    }
    out.push(ConfigOption::{
      id,
      name,
      category,
      kind,
      current_value,
      options: values,
    })
  }
  out
}

///|
pub fn parse_initialize_result(
  json : Json,
) -> InitializeResult raise AcpError {
  guard json is Object(obj) else {
    raise ProtocolError("initialize result must be an object")
  }
  let protocol_version = match obj.get("protocolVersion") {
    Some(Number(n, ..)) => n.to_int()
    _ => 1
  }
  let agent_info : AgentInfo? = match obj.get("agentInfo") {
    Some(Object(info)) =>
      match get_string(info, "name") {
        Some(name) =>
          Some(AgentInfo::{ name, version: get_string(info, "version") })
        None => None
      }
    _ => None
  }
  let auth_methods : Array[AuthMethod] = []
  if obj.get("authMethods") is Some(Array(items)) {
    for item in items {
      guard item is Object(m) else { continue }
      guard get_string(m, "id") is Some(id) else { continue }
      auth_methods.push(AuthMethod::{
        id,
        name: get_string(m, "name").unwrap_or(id),
      })
    }
  }
  let load_session = match obj.get("agentCapabilities") {
    Some(Object(caps)) =>
      caps.get("loadSession") is Some(True) ||
      caps.get("load_session") is Some(True)
    _ => false
  }
  InitializeResult::{ protocol_version, agent_info, auth_methods, load_session }
}

///|
pub fn parse_new_session_result(
  json : Json,
) -> NewSessionResult raise AcpError {
  guard json is Object(obj) else {
    raise ProtocolError("session/new result must be an object")
  }
  guard get_string(obj, "sessionId") is Some(session_id) else {
    raise ProtocolError("session/new result missing sessionId")
  }
  let config_options = parse_config_options(obj.get("configOptions"))

  let models : Array[ModelOption] = []
  let mut current_model_id : String? = None
  if obj.get("models") is Some(Object(models_obj)) {
    current_model_id = get_string(models_obj, "currentModelId")
    if models_obj.get("availableModels") is Some(Array(avail)) {
      for item in avail {
        guard item is Object(m) else { continue }
        guard get_string(m, "modelId") is Some(id) else { continue }
        models.push(ModelOption::{
          id,
          name: get_string(m, "name").unwrap_or(id),
        })
      }
    }
  }

  let modes : Array[ModeOption] = []
  let mut current_mode_id : String? = None
  if obj.get("modes") is Some(Object(modes_obj)) {
    current_mode_id = get_string(modes_obj, "currentModeId")
    if modes_obj.get("availableModes") is Some(Array(avail)) {
      for item in avail {
        guard item is Object(m) else { continue }
        guard get_string(m, "id") is Some(id) else { continue }
        modes.push(ModeOption::{
          id,
          name: get_string(m, "name").unwrap_or(id),
          description: get_string(m, "description"),
        })
      }
    }
  }

  NewSessionResult::{
    session_id,
    config_options,
    models,
    current_model_id,
    modes,
    current_mode_id,
  }
}

///|
fn extract_chunk_text(obj : Map[String, Json]) -> String? {
  match obj.get("content") {
    Some(Object(content_obj)) =>
      if get_string(content_obj, "type") == Some("text") {
        get_string(content_obj, "text")
      } else {
        None
      }
    _ => None
  }
}

///|
fn parse_tool_call_event(obj : Map[String, Json]) -> ToolCallEvent {
  ToolCallEvent::{
    tool_call_id: get_string(obj, "toolCallId").unwrap_or(""),
    title: get_string(obj, "title"),
    tool_name: get_string(obj, "name"),
    status: get_string(obj, "status"),
    raw_input: obj.get("rawInput"),
    raw_output: obj.get("rawOutput"),
  }
}

///|
fn parse_usage_event(obj : Map[String, Json]) -> UsageEvent {
  let mut input_tokens = get_int64(obj, "inputTokens")
  let mut output_tokens = get_int64(obj, "outputTokens")
  if obj.get("_meta") is Some(Object(meta)) &&
    meta.get("antigravity") is Some(Object(ag)) &&
    ag.get("turnUsage") is Some(Object(turn_usage)) {
    if input_tokens is None {
      input_tokens = get_int64(turn_usage, "inputTokens")
    }
    if output_tokens is None {
      output_tokens = get_int64(turn_usage, "outputTokens")
    }
  }
  UsageEvent::{
    used: get_int64(obj, "used"),
    size: get_int64(obj, "size"),
    input_tokens,
    output_tokens,
  }
}

///|
pub fn parse_session_notification(params : Json?) -> SessionNotification? {
  guard params is Some(Object(obj)) else { return None }
  guard get_string(obj, "sessionId") is Some(session_id) else { return None }
  guard obj.get("update") is Some(Object(upd_obj) as raw_upd) else {
    return None
  }
  guard get_string(upd_obj, "sessionUpdate") is Some(kind) else { return None }

  let update : SessionUpdate = match kind {
    "agent_message_chunk" =>
      match extract_chunk_text(upd_obj) {
        Some(text) => SessionUpdate::AgentMessageChunk(text)
        None => SessionUpdate::Other(kind, raw_upd)
      }
    "agent_thought_chunk" =>
      match extract_chunk_text(upd_obj) {
        Some(text) => SessionUpdate::AgentThoughtChunk(text)
        None => SessionUpdate::Other(kind, raw_upd)
      }
    "tool_call" => SessionUpdate::ToolCall(parse_tool_call_event(upd_obj))
    "tool_call_update" =>
      SessionUpdate::ToolCallUpdate(parse_tool_call_event(upd_obj))
    "usage_update" => SessionUpdate::UsageUpdate(parse_usage_event(upd_obj))
    "session_info_update" =>
      SessionUpdate::SessionInfoUpdate(get_string(upd_obj, "title"))
    "config_option_update" =>
      SessionUpdate::ConfigOptionUpdate(
        parse_config_options(upd_obj.get("configOptions")),
      )
    "current_mode_update" =>
      match get_string(upd_obj, "currentModeId") {
        Some(mode_id) => SessionUpdate::CurrentModeUpdate(mode_id)
        None => SessionUpdate::Other(kind, raw_upd)
      }
    _ => SessionUpdate::Other(kind, raw_upd)
  }
  Some(SessionNotification::{ session_id, update })
}

///|
pub fn parse_permission_request(
  params : Json?,
) -> PermissionRequest raise AcpError {
  guard params is Some(Object(obj)) else {
    raise ProtocolError("session/request_permission params must be an object")
  }
  guard get_string(obj, "sessionId") is Some(session_id) else {
    raise ProtocolError("session/request_permission missing sessionId")
  }
  guard obj.get("toolCall") is Some(Object(tc)) else {
    raise ProtocolError("session/request_permission missing toolCall")
  }
  guard get_string(tc, "toolCallId") is Some(tool_call_id) else {
    raise ProtocolError("session/request_permission missing toolCallId")
  }
  let title = get_string(tc, "title").unwrap_or(tool_call_id)
  let options : Array[PermissionOption] = []
  if obj.get("options") is Some(Array(opt_items)) {
    for item in opt_items {
      guard item is Object(o) else { continue }
      guard get_string(o, "optionId") is Some(option_id) else { continue }
      options.push(PermissionOption::{
        option_id,
        name: get_string(o, "name").unwrap_or(option_id),
        kind: get_string(o, "kind").unwrap_or("allow_once"),
      })
    }
  }
  PermissionRequest::{
    session_id,
    tool_call_id,
    title,
    tool_name: get_string(tc, "name"),
    raw_input: tc.get("rawInput"),
    options,
  }
}
