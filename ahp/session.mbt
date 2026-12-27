///|
/// AHP `SessionStatus` 位标志常量（对应 `channels-session/state.ts`）。
pub let status_idle : Int = 1

///|
pub let status_error : Int = 2

///|
pub let status_in_progress : Int = 8

///|
pub let status_input_needed : Int = 24

///|
pub let status_is_read : Int = 32

///|
pub let status_is_archived : Int = 64

///|
/// 互斥的活动状态位掩码（bits 0..4），保留 `IsRead` / `IsArchived` 正交标志位。
pub let status_activity_mask : Int = 31

///|
/// 替换状态值中的活动位，同时保留 `IsRead` / `IsArchived` 标志位。
pub fn with_activity_status(current : Int, activity : Int) -> Int {
  (current & status_activity_mask.lnot()) | activity
}

///|
/// 设置或清除单个状态标志位（例如 `status_is_read` / `status_is_archived`）。
pub fn with_status_flag(current : Int, flag : Int, enabled : Bool) -> Int {
  if enabled {
    current | flag
  } else {
    current & flag.lnot()
  }
}

///|
/// 会话生命周期状态（对应 AHP `SessionLifecycle`）。
#derive(Eq, Debug)
pub(all) enum SessionLifecycle {
  Creating
  Ready
  Failed
}

///|
pub fn SessionLifecycle::to_wire_string(self : SessionLifecycle) -> String {
  match self {
    Creating => "creating"
    Ready => "ready"
    Failed => "failed"
  }
}

///|
/// 会话目录中的单个 Chat 摘要（对应 AHP `ChatSummary`）。
#derive(Eq, Debug)
pub(all) struct ChatSummary {
  resource : String
  title : String
  status : Int
  modified_at : String
  working_directories : Array[String]?
}

///|
pub fn ChatSummary::to_json(self : ChatSummary) -> Json {
  let obj : Map[String, Json] = {
    "resource": Json::string(self.resource),
    "title": Json::string(self.title),
    "status": Json::number(self.status.to_double()),
    "modifiedAt": Json::string(self.modified_at),
    "origin": Json::object({ "kind": Json::string("user") }),
  }
  if self.working_directories is Some(dirs) {
    obj["workingDirectories"] = Json::array(dirs.map(d => Json::string(d)))
  }
  Json::object(obj)
}

///|
/// 单个会话的完整频道状态（对应 `ahp-session:` 上的 `SessionState`）。
#derive(Eq, Debug)
pub(all) struct SessionState {
  provider : String
  mut title : String
  mut status : Int
  mut lifecycle : SessionLifecycle
  active_clients : Array[Json]
  chats : Array[ChatSummary]
  default_chat : String
  working_directories : Array[String]?
  config_values : Json
}

///|
pub fn SessionState::to_json(self : SessionState) -> Json {
  let obj : Map[String, Json] = {
    "provider": Json::string(self.provider),
    "title": Json::string(self.title),
    "status": Json::number(self.status.to_double()),
    "lifecycle": Json::string(self.lifecycle.to_wire_string()),
    "activeClients": Json::array(self.active_clients),
    "chats": Json::array(self.chats.map(c => c.to_json())),
    "defaultChat": Json::string(self.default_chat),
    "config": Json::object({
      "schema": Json::object({
        "type": Json::string("object"),
        "properties": Json::object({}),
      }),
      "values": self.config_values,
    }),
  }
  if self.working_directories is Some(dirs) {
    obj["workingDirectories"] = Json::array(dirs.map(d => Json::string(d)))
  }
  Json::object(obj)
}

///|
/// 根频道会话列表与 `root/sessionAdded` 使用的轻量摘要（对应 AHP `SessionSummary`）。
#derive(Eq, Debug)
pub(all) struct SessionSummary {
  resource : String
  provider : String
  title : String
  status : Int
  created_at : String
  modified_at : String
  working_directories : Array[String]?
  chats : Array[ChatSummary]
  default_chat : String
}

///|
pub fn SessionSummary::to_json(self : SessionSummary) -> Json {
  let obj : Map[String, Json] = {
    "resource": Json::string(self.resource),
    "provider": Json::string(self.provider),
    "title": Json::string(self.title),
    "status": Json::number(self.status.to_double()),
    "createdAt": Json::string(self.created_at),
    "modifiedAt": Json::string(self.modified_at),
    "chats": Json::array(self.chats.map(c => c.to_json())),
    "defaultChat": Json::string(self.default_chat),
  }
  if self.working_directories is Some(dirs) {
    obj["workingDirectories"] = Json::array(dirs.map(d => Json::string(d)))
  }
  Json::object(obj)
}
