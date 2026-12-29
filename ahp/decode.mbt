///|
/// AHP 1.2.0 强类型反序列化（`from_json`），与各类型文件中的 `to_json` 对称配套，
/// 供第三方 AHP Client、多 Host 状态镜像或协议测试桩直接将收到的 JSON 解码为结构体。

///|
fn req_obj(
  json : Json,
  ctx : String,
) -> Map[String, Json] raise AhpDecodeError {
  match json {
    Object(obj) => obj
    _ => raise DecodeError("expected JSON object for \{ctx}")
  }
}

///|
fn req_str(
  obj : Map[String, Json],
  key : String,
  ctx : String,
) -> String raise AhpDecodeError {
  match obj.get(key) {
    Some(String(s)) => s
    _ => raise DecodeError("missing string field '\{key}' in \{ctx}")
  }
}

///|
fn opt_str_list(obj : Map[String, Json], key : String) -> Array[String]? {
  guard obj.get(key) is Some(Array(items)) else { return None }
  let out : Array[String] = []
  for item in items {
    if item is String(s) {
      out.push(s)
    }
  }
  Some(out)
}

///|
pub fn ServerInfo::from_json(json : Json) -> ServerInfo raise AhpDecodeError {
  let obj = req_obj(json, "ServerInfo")
  ServerInfo::{
    name: req_str(obj, "name", "ServerInfo"),
    version: json_str(obj, "version").unwrap_or("0.0.0"),
  }
}

///|
pub fn SessionModelInfo::from_json(
  json : Json,
) -> SessionModelInfo raise AhpDecodeError {
  let obj = req_obj(json, "SessionModelInfo")
  let id = req_str(obj, "id", "SessionModelInfo")
  SessionModelInfo::{
    id,
    provider: json_str(obj, "provider").unwrap_or(""),
    name: json_str(obj, "name").unwrap_or(id),
    max_context_window: json_int64(obj, "maxContextWindow"),
  }
}

///|
pub fn AgentInfo::from_json(json : Json) -> AgentInfo raise AhpDecodeError {
  let obj = req_obj(json, "AgentInfo")
  let provider = req_str(obj, "provider", "AgentInfo")
  let models : Array[SessionModelInfo] = []
  if obj.get("models") is Some(Array(items)) {
    for item in items {
      models.push(SessionModelInfo::from_json(item))
    }
  }
  AgentInfo::{
    provider,
    display_name: json_str(obj, "displayName").unwrap_or(provider),
    description: json_str(obj, "description").unwrap_or(""),
    models,
  }
}

///|
pub fn RootState::from_json(json : Json) -> RootState raise AhpDecodeError {
  let obj = req_obj(json, "RootState")
  let agents : Array[AgentInfo] = []
  if obj.get("agents") is Some(Array(items)) {
    for item in items {
      agents.push(AgentInfo::from_json(item))
    }
  }
  RootState::{
    agents,
    active_sessions: json_int(obj, "activeSessions").unwrap_or(0),
  }
}

///|
pub fn Snapshot::from_json(json : Json) -> Snapshot raise AhpDecodeError {
  let obj = req_obj(json, "Snapshot")
  let state = match obj.get("state") {
    Some(s) => s
    None => raise DecodeError("missing field 'state' in Snapshot")
  }
  Snapshot::{
    resource: req_str(obj, "resource", "Snapshot"),
    state,
    from_seq: json_int64(obj, "fromSeq").unwrap_or(0L),
  }
}

///|
pub fn InitializeResult::from_json(
  json : Json,
) -> InitializeResult raise AhpDecodeError {
  let obj = req_obj(json, "InitializeResult")
  let server_info = match obj.get("serverInfo") {
    Some(info) => ServerInfo::from_json(info)
    None => ServerInfo::{ name: "unknown", version: "0.0.0" }
  }
  let snapshots : Array[Snapshot] = []
  if obj.get("snapshots") is Some(Array(items)) {
    for item in items {
      snapshots.push(Snapshot::from_json(item))
    }
  }
  let path_style : String? = match obj.get("environment") {
    Some(Object(env_obj)) => json_str(env_obj, "pathStyle")
    _ => None
  }
  InitializeResult::{
    protocol_version: req_str(obj, "protocolVersion", "InitializeResult"),
    server_seq: json_int64(obj, "serverSeq").unwrap_or(0L),
    server_info,
    snapshots,
    default_directory: json_str(obj, "defaultDirectory"),
    path_style,
  }
}

///|
pub fn SessionLifecycle::from_wire_string(
  raw : String,
) -> SessionLifecycle raise AhpDecodeError {
  match raw {
    "creating" => SessionLifecycle::Creating
    "ready" => SessionLifecycle::Ready
    "failed" => SessionLifecycle::Failed
    _ => raise DecodeError("unknown SessionLifecycle '\{raw}'")
  }
}

///|
pub fn ChatSummary::from_json(json : Json) -> ChatSummary raise AhpDecodeError {
  let obj = req_obj(json, "ChatSummary")
  ChatSummary::{
    resource: req_str(obj, "resource", "ChatSummary"),
    title: json_str(obj, "title").unwrap_or("Chat"),
    status: json_int(obj, "status").unwrap_or(status_idle),
    modified_at: json_str(obj, "modifiedAt").unwrap_or(""),
    working_directories: opt_str_list(obj, "workingDirectories"),
  }
}

///|
pub fn SessionState::from_json(
  json : Json,
) -> SessionState raise AhpDecodeError {
  let obj = req_obj(json, "SessionState")
  let lifecycle = match json_str(obj, "lifecycle") {
    Some(s) => SessionLifecycle::from_wire_string(s)
    None => SessionLifecycle::Ready
  }
  let active_clients : Array[Json] = match obj.get("activeClients") {
    Some(Array(items)) => items
    _ => []
  }
  let chats : Array[ChatSummary] = []
  if obj.get("chats") is Some(Array(items)) {
    for item in items {
      chats.push(ChatSummary::from_json(item))
    }
  }
  let (config_schema, config_values) = match obj.get("config") {
    Some(Object(cfg_obj)) =>
      (
        cfg_obj.get("schema").unwrap_or(Json::object({})),
        cfg_obj.get("values").unwrap_or(Json::object({})),
      )
    _ => (Json::object({}), Json::object({}))
  }
  SessionState::{
    provider: req_str(obj, "provider", "SessionState"),
    title: json_str(obj, "title").unwrap_or(""),
    status: json_int(obj, "status").unwrap_or(status_idle),
    lifecycle,
    active_clients,
    chats,
    default_chat: req_str(obj, "defaultChat", "SessionState"),
    working_directories: opt_str_list(obj, "workingDirectories"),
    config_schema,
    config_values,
  }
}

///|
pub fn SessionSummary::from_json(
  json : Json,
) -> SessionSummary raise AhpDecodeError {
  let obj = req_obj(json, "SessionSummary")
  let chats : Array[ChatSummary] = []
  if obj.get("chats") is Some(Array(items)) {
    for item in items {
      chats.push(ChatSummary::from_json(item))
    }
  }
  SessionSummary::{
    resource: req_str(obj, "resource", "SessionSummary"),
    provider: req_str(obj, "provider", "SessionSummary"),
    title: json_str(obj, "title").unwrap_or(""),
    status: json_int(obj, "status").unwrap_or(status_idle),
    created_at: json_str(obj, "createdAt").unwrap_or(""),
    modified_at: json_str(obj, "modifiedAt").unwrap_or(""),
    working_directories: opt_str_list(obj, "workingDirectories"),
    chats,
    default_chat: req_str(obj, "defaultChat", "SessionSummary"),
  }
}

///|
pub fn TurnState::from_wire_string(
  raw : String,
) -> TurnState raise AhpDecodeError {
  match raw {
    "complete" => TurnState::Complete
    "cancelled" => TurnState::Cancelled
    "error" => TurnState::Error
    _ => raise DecodeError("unknown TurnState '\{raw}'")
  }
}

///|
pub fn ToolCallPart::from_json(
  json : Json,
) -> ToolCallPart raise AhpDecodeError {
  let outer = req_obj(json, "ToolCallPart")
  let tc = match outer.get("toolCall") {
    Some(inner) => req_obj(inner, "ToolCallPart.toolCall")
    None => outer
  }
  let tool_call_id = req_str(tc, "toolCallId", "ToolCallPart")
  let tool_name = json_str(tc, "toolName").unwrap_or(tool_call_id)
  let display_name = json_str(tc, "displayName").unwrap_or(tool_name)
  let options : Array[Json]? = match tc.get("options") {
    Some(Array(arr)) => Some(arr)
    _ => None
  }
  let content : Array[Json]? = match tc.get("content") {
    Some(Array(arr)) => Some(arr)
    _ => None
  }
  ToolCallPart::{
    tool_call_id,
    tool_name,
    display_name,
    status: json_str(tc, "status").unwrap_or("streaming"),
    invocation_message: json_str(tc, "invocationMessage").unwrap_or(
      display_name,
    ),
    tool_input: json_str(tc, "toolInput"),
    confirmed: json_str(tc, "confirmed"),
    options,
    success: json_bool(tc, "success"),
    past_tense_message: json_str(tc, "pastTenseMessage"),
    content,
    cancellation_reason: json_str(tc, "reason"),
  }
}

///|
pub fn ResponsePart::from_json(
  json : Json,
) -> ResponsePart raise AhpDecodeError {
  let obj = req_obj(json, "ResponsePart")
  match req_str(obj, "kind", "ResponsePart") {
    "markdown" =>
      ResponsePart::Markdown(MarkdownPart::{
        id: req_str(obj, "id", "MarkdownPart"),
        content: json_str(obj, "content").unwrap_or(""),
      })
    "reasoning" =>
      ResponsePart::Reasoning(ReasoningPart::{
        id: req_str(obj, "id", "ReasoningPart"),
        content: json_str(obj, "content").unwrap_or(""),
      })
    "toolCall" => ResponsePart::ToolCall(ToolCallPart::from_json(json))
    "error" => ResponsePart::Error(json)
    other => raise DecodeError("unknown ResponsePart kind '\{other}'")
  }
}

///|
fn decode_response_parts(
  obj : Map[String, Json],
) -> Array[ResponsePart] raise AhpDecodeError {
  let parts : Array[ResponsePart] = []
  if obj.get("responseParts") is Some(Array(items)) {
    for item in items {
      parts.push(ResponsePart::from_json(item))
    }
  }
  parts
}

///|
pub fn ActiveTurn::from_json(json : Json) -> ActiveTurn raise AhpDecodeError {
  let obj = req_obj(json, "ActiveTurn")
  ActiveTurn::{
    id: req_str(obj, "id", "ActiveTurn"),
    started_at: json_str(obj, "startedAt").unwrap_or(""),
    message: obj.get("message").unwrap_or(Json::object({})),
    response_parts: decode_response_parts(obj),
    usage: obj.get("usage"),
  }
}

///|
pub fn CompletedTurn::from_json(
  json : Json,
) -> CompletedTurn raise AhpDecodeError {
  let obj = req_obj(json, "CompletedTurn")
  let state_raw = json_str(obj, "state").unwrap_or("complete")
  CompletedTurn::{
    id: req_str(obj, "id", "CompletedTurn"),
    started_at: json_str(obj, "startedAt").unwrap_or(""),
    duration: json_int64(obj, "duration").unwrap_or(0L),
    message: obj.get("message").unwrap_or(Json::object({})),
    response_parts: decode_response_parts(obj),
    usage: obj.get("usage"),
    state: TurnState::from_wire_string(state_raw),
  }
}

///|
pub fn ChatState::from_json(json : Json) -> ChatState raise AhpDecodeError {
  let obj = req_obj(json, "ChatState")
  let turns : Array[CompletedTurn] = []
  if obj.get("turns") is Some(Array(items)) {
    for item in items {
      turns.push(CompletedTurn::from_json(item))
    }
  }
  let active_turn : ActiveTurn? = match obj.get("activeTurn") {
    Some(Null) | None => None
    Some(raw) => Some(ActiveTurn::from_json(raw))
  }
  let config_values : Json? = match obj.get("config") {
    Some(Object(cfg)) => cfg.get("values")
    _ => None
  }
  ChatState::{
    resource: req_str(obj, "resource", "ChatState"),
    title: json_str(obj, "title").unwrap_or("Chat"),
    status: json_int(obj, "status").unwrap_or(status_idle),
    modified_at: json_str(obj, "modifiedAt").unwrap_or(""),
    working_directories: opt_str_list(obj, "workingDirectories"),
    turns,
    active_turn,
    config_values,
  }
}

///|
pub fn ActionOrigin::from_json(
  json : Json,
) -> ActionOrigin raise AhpDecodeError {
  let obj = req_obj(json, "ActionOrigin")
  ActionOrigin::{
    client_id: req_str(obj, "clientId", "ActionOrigin"),
    client_seq: json_int64(obj, "clientSeq").unwrap_or(0L),
  }
}

///|
pub fn ActionEnvelope::from_json(
  json : Json,
) -> ActionEnvelope raise AhpDecodeError {
  let obj = req_obj(json, "ActionEnvelope")
  let action = match obj.get("action") {
    Some(a) => a
    None => raise DecodeError("missing field 'action' in ActionEnvelope")
  }
  let origin : ActionOrigin? = match obj.get("origin") {
    Some(Null) | None => None
    Some(raw) => Some(ActionOrigin::from_json(raw))
  }
  ActionEnvelope::{
    channel: req_str(obj, "channel", "ActionEnvelope"),
    action,
    server_seq: json_int64(obj, "serverSeq").unwrap_or(0L),
    origin,
    rejection_reason: json_str(obj, "rejectionReason"),
  }
}

///|
pub fn ResourceMetadata::from_json(
  json : Json,
) -> ResourceMetadata raise AhpDecodeError {
  let obj = req_obj(json, "ResourceMetadata")
  ResourceMetadata::{
    uri: req_str(obj, "uri", "ResourceMetadata"),
    resource_type: req_str(obj, "type", "ResourceMetadata"),
    size: json_int64(obj, "size"),
    mtime: json_str(obj, "mtime"),
    ctime: json_str(obj, "ctime"),
  }
}

///|
pub fn DirectoryEntry::from_json(
  json : Json,
) -> DirectoryEntry raise AhpDecodeError {
  let obj = req_obj(json, "DirectoryEntry")
  DirectoryEntry::{
    name: req_str(obj, "name", "DirectoryEntry"),
    entry_type: req_str(obj, "type", "DirectoryEntry"),
  }
}

///|
pub fn ResourceContent::from_json(
  json : Json,
) -> ResourceContent raise AhpDecodeError {
  let obj = req_obj(json, "ResourceContent")
  ResourceContent::{
    data: req_str(obj, "data", "ResourceContent"),
    encoding: json_str(obj, "encoding").unwrap_or("utf-8"),
    content_type: json_str(obj, "contentType").unwrap_or(
      "application/octet-stream",
    ),
  }
}

///|
pub fn ResolvedSessionConfig::from_json(
  json : Json,
) -> ResolvedSessionConfig raise AhpDecodeError {
  let obj = req_obj(json, "ResolvedSessionConfig")
  ResolvedSessionConfig::{
    schema: obj.get("schema").unwrap_or(Json::object({})),
    values: obj.get("values").unwrap_or(Json::object({})),
  }
}
