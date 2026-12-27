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
  mut content : String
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
  mut content : String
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
/// Turn 响应流中的单个分片（Markdown / 思考过程 / 工具调用 / 错误）。
#derive(Eq, Debug)
pub(all) enum ResponsePart {
  Markdown(MarkdownPart)
  Reasoning(ReasoningPart)
  ToolCall(Json)
  Error(Json)
}

///|
pub fn ResponsePart::to_json(self : ResponsePart) -> Json {
  match self {
    Markdown(p) => p.to_json()
    Reasoning(p) => p.to_json()
    ToolCall(tc) =>
      Json::object({ "kind": Json::string("toolCall"), "toolCall": tc })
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
}

///|
pub fn ActiveTurn::to_json(self : ActiveTurn) -> Json {
  Json::object({
    "id": Json::string(self.id),
    "startedAt": Json::string(self.started_at),
    "message": self.message,
    "responseParts": Json::array(self.response_parts.map(p => p.to_json())),
  })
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
  state : TurnState
}

///|
pub fn CompletedTurn::to_json(self : CompletedTurn) -> Json {
  Json::object({
    "id": Json::string(self.id),
    "startedAt": Json::string(self.started_at),
    "duration": Json::number(self.duration.to_double()),
    "message": self.message,
    "responseParts": Json::array(self.response_parts.map(p => p.to_json())),
    "state": Json::string(self.state.to_wire_string()),
  })
}

///|
/// 单个 Chat 频道的完整状态（对应 `ahp-chat:` 上的 `ChatState`）。
#derive(Eq, Debug)
pub(all) struct ChatState {
  resource : String
  mut title : String
  mut status : Int
  mut modified_at : String
  working_directories : Array[String]?
  turns : Array[CompletedTurn]
  mut active_turn : ActiveTurn?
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
  Json::object(obj)
}
