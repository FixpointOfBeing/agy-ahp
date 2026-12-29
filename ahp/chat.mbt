///|
/// 单个 Turn 的结束状态（对应 AHP `TurnState`）。
#derive(Eq, Debug)
pub(all) enum TurnState {
  Complete
  Cancelled
  Error
}

///|
pub fn TurnState::to_wire_string(self : TurnState) -> String {
  match self {
    Complete => "complete"
    Cancelled => "cancelled"
    Error => "error"
  }
}

///|
/// Markdown 响应分片（对应 AHP `MarkdownResponsePart`）。
#derive(Eq, Debug)
pub(all) struct MarkdownPart {
  id : String
  content : String
}

///|
pub fn MarkdownPart::to_json(self : MarkdownPart) -> Json {
  Json::object({
    "kind": Json::string("markdown"),
    "id": Json::string(self.id),
    "content": Json::string(self.content),
  })
}

///|
/// 模型思考过程分片（对应 AHP `ReasoningResponsePart`）。
#derive(Eq, Debug)
pub(all) struct ReasoningPart {
  id : String
  content : String
}

///|
pub fn ReasoningPart::to_json(self : ReasoningPart) -> Json {
  Json::object({
    "kind": Json::string("reasoning"),
    "id": Json::string(self.id),
    "content": Json::string(self.content),
  })
}

///|
/// 工具调用生命周期状态（对应 AHP `ToolCallState` 扁平 JSON 结构）。
#derive(Eq, Debug)
pub(all) struct ToolCallPart {
  tool_call_id : String
  tool_name : String
  display_name : String
  status : String
  invocation_message : String
  tool_input : String?
  confirmed : String?
  options : Array[Json]?
  success : Bool?
  past_tense_message : String?
  content : Array[Json]?
  cancellation_reason : String?
}

///|
pub fn ToolCallPart::to_json(self : ToolCallPart) -> Json {
  let tc : Map[String, Json] = {
    "toolCallId": Json::string(self.tool_call_id),
    "toolName": Json::string(self.tool_name),
    "displayName": Json::string(self.display_name),
    "intention": Json::string(self.display_name),
    "status": Json::string(self.status),
    "invocationMessage": Json::string(self.invocation_message),
  }
  if self.tool_input is Some(input) {
    tc["toolInput"] = Json::string(input)
  }
  if self.confirmed is Some(c) {
    tc["confirmed"] = Json::string(c)
  }
  if self.options is Some(opts) {
    tc["options"] = Json::array(opts)
  }
  if self.success is Some(ok) {
    tc["success"] = Json::boolean(ok)
  }
  if self.past_tense_message is Some(msg) {
    tc["pastTenseMessage"] = Json::string(msg)
  }
  if self.content is Some(blocks) {
    tc["content"] = Json::array(blocks)
  }
  if self.cancellation_reason is Some(reason) {
    tc["reason"] = Json::string(reason)
  }
  Json::object({
    "kind": Json::string("toolCall"),
    "toolCall": Json::object(tc),
  })
}

///|
/// Turn 响应流中的单个分片（Markdown / 思考过程 / 工具调用 / 错误）。
#derive(Eq, Debug)
pub(all) enum ResponsePart {
  Markdown(MarkdownPart)
  Reasoning(ReasoningPart)
  ToolCall(ToolCallPart)
  Error(Json)
}

///|
pub fn ResponsePart::to_json(self : ResponsePart) -> Json {
  match self {
    Markdown(p) => p.to_json()
    Reasoning(p) => p.to_json()
    ToolCall(tc) => tc.to_json()
    Error(err) => err
  }
}

///|
/// 正在流式生成中的 Turn（对应 AHP `ActiveTurn`）。
#derive(Eq, Debug)
pub(all) struct ActiveTurn {
  id : String
  started_at : String
  message : Json
  response_parts : Array[ResponsePart]
  usage : Json?
}

///|
pub fn ActiveTurn::to_json(self : ActiveTurn) -> Json {
  let obj : Map[String, Json] = {
    "id": Json::string(self.id),
    "startedAt": Json::string(self.started_at),
    "message": self.message,
    "responseParts": Json::array(self.response_parts.map(p => p.to_json())),
  }
  if self.usage is Some(u) {
    obj["usage"] = u
  }
  Json::object(obj)
}

///|
/// 已结束的 Turn 历史记录（对应 AHP `MaterializedTurn`）。
#derive(Eq, Debug)
pub(all) struct CompletedTurn {
  id : String
  started_at : String
  duration : Int64
  message : Json
  response_parts : Array[ResponsePart]
  usage : Json?
  state : TurnState
}

///|
pub fn CompletedTurn::to_json(self : CompletedTurn) -> Json {
  let obj : Map[String, Json] = {
    "id": Json::string(self.id),
    "startedAt": Json::string(self.started_at),
    "duration": Json::number(self.duration.to_double()),
    "message": self.message,
    "responseParts": Json::array(self.response_parts.map(p => p.to_json())),
    "state": Json::string(self.state.to_wire_string()),
  }
  if self.usage is Some(u) {
    obj["usage"] = u
  }
  Json::object(obj)
}

///|
/// 单个 Chat 频道的完整状态（对应 `ahp-chat:` 上的 `ChatState`）。
#derive(Eq, Debug)
pub(all) struct ChatState {
  resource : String
  mut title : String
  status : Int
  mut modified_at : String
  working_directories : Array[String]?
  turns : Array[CompletedTurn]
  active_turn : ActiveTurn?
  config_values : Json?
}

///|
pub fn ChatState::to_summary(self : ChatState) -> ChatSummary {
  ChatSummary::{
    resource: self.resource,
    title: self.title,
    status: self.status,
    modified_at: self.modified_at,
    working_directories: self.working_directories,
  }
}

///|
pub fn ChatState::to_json(self : ChatState) -> Json {
  let obj : Map[String, Json] = {
    "resource": Json::string(self.resource),
    "title": Json::string(self.title),
    "status": Json::number(self.status.to_double()),
    "modifiedAt": Json::string(self.modified_at),
    "origin": Json::object({ "kind": Json::string("user") }),
    "turns": Json::array(self.turns.map(t => t.to_json())),
  }
  if self.working_directories is Some(dirs) {
    obj["workingDirectories"] = Json::array(dirs.map(d => Json::string(d)))
  }
  if self.active_turn is Some(active) {
    obj["activeTurn"] = active.to_json()
  }
  if self.config_values is Some(values) {
    obj["config"] = Json::object({ "values": values })
  }
  Json::object(obj)
}
