///|
/// ACP v1 线协议 JSON 解析器（将无类型 `Json` 安全解码为 `types.mbt` 中的强类型结构）。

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
fn parse_config_option_values(json : Json?) -> Array[ConfigOptionValue] {
  let values : Array[ConfigOptionValue] = []
  guard json is Some(Array(items)) else { return values }
  for item in items {
    guard item is Object(opt_obj) else { continue }
    guard get_string(opt_obj, "value") is Some(val) else { continue }
    values.push(ConfigOptionValue::{
      value: val,
      name: get_string(opt_obj, "name").unwrap_or(val),
      description: get_string(opt_obj, "description"),
    })
  }
  values
}

///|
fn parse_config_options(json : Json?) -> Array[ConfigOption] {
  let out : Array[ConfigOption] = []
  guard json is Some(Array(items)) else { return out }
  for item in items {
    guard item is Object(obj) else { continue }
    guard get_string(obj, "id") is Some(id) else { continue }
    let current_value = match obj.get("currentValue") {
      Some(String(s)) => s
      Some(True) => "true"
      Some(False) => "false"
      _ => ""
    }
    out.push(ConfigOption::{
      id,
      name: get_string(obj, "name").unwrap_or(id),
      category: get_string(obj, "category"),
      kind: get_string(obj, "type").unwrap_or("select"),
      current_value,
      options: parse_config_option_values(obj.get("options")),
    })
  }
  out
}

///|
fn parse_legacy_models(json : Json?) -> (Array[ModelOption], String?) {
  let models : Array[ModelOption] = []
  guard json is Some(Object(models_obj)) else { return (models, None) }
  let current_id = get_string(models_obj, "currentModelId")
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
  (models, current_id)
}

///|
fn parse_legacy_modes(json : Json?) -> (Array[ModeOption], String?) {
  let modes : Array[ModeOption] = []
  guard json is Some(Object(modes_obj)) else { return (modes, None) }
  let current_id = get_string(modes_obj, "currentModeId")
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
  (modes, current_id)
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
  let (models, current_model_id) = parse_legacy_models(obj.get("models"))
  let (modes, current_mode_id) = parse_legacy_modes(obj.get("modes"))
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
  guard obj.get("content") is Some(Object(content_obj)) else { return None }
  if get_string(content_obj, "type") == Some("text") {
    get_string(content_obj, "text")
  } else {
    None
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
    title: get_string(tc, "title").unwrap_or(tool_call_id),
    tool_name: get_string(tc, "name"),
    raw_input: tc.get("rawInput"),
    options,
  }
}
