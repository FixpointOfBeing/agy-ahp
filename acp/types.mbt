///|
/// ACP v1 协议数据结构定义（纯数据类型，JSON 解码函数拆分在同包的 `parse.mbt` 中）。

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
