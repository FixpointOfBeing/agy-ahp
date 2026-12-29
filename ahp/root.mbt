///|
/// 服务端实现标识（对应 AHP `Implementation`，仅作信息展示与日志用途）。
#derive(Eq, Debug)
pub(all) struct ServerInfo {
  name : String
  version : String
}

///|
pub fn ServerInfo::to_json(self : ServerInfo) -> Json {
  Json::object({
    "name": Json::string(self.name),
    "version": Json::string(self.version),
  })
}

///|
/// Agent 提供的单个可选模型信息（对应 AHP `SessionModelInfo`）。
#derive(Eq, Debug)
pub(all) struct SessionModelInfo {
  id : String
  provider : String
  name : String
  max_context_window : Int64?
}

///|
pub fn SessionModelInfo::to_json(self : SessionModelInfo) -> Json {
  let obj : Map[String, Json] = {
    "id": Json::string(self.id),
    "provider": Json::string(self.provider),
    "name": Json::string(self.name),
  }
  if self.max_context_window is Some(limit) {
    obj["maxContextWindow"] = Json::number(limit.to_double())
  }
  Json::object(obj)
}

///|
/// 根频道展示的单个 Agent 后端（对应 AHP `AgentInfo`）。
#derive(Eq, Debug)
pub(all) struct AgentInfo {
  provider : String
  display_name : String
  description : String
  models : Array[SessionModelInfo]
}

///|
pub fn AgentInfo::to_json(self : AgentInfo) -> Json {
  Json::object({
    "provider": Json::string(self.provider),
    "displayName": Json::string(self.display_name),
    "description": Json::string(self.description),
    "models": Json::array(self.models.map(m => m.to_json())),
    // 显式声明空列表，告知客户端宿主已自行完成模型鉴权，无需再触发协议层认证流程
    "protectedResources": Json::array([]),
  })
}

///|
/// `ahp-root://` 频道全局状态（对应 AHP `RootState`）。
#derive(Eq, Debug)
pub(all) struct RootState {
  agents : Array[AgentInfo]
  active_sessions : Int
}

///|
pub fn RootState::to_json(self : RootState) -> Json {
  Json::object({
    "agents": Json::array(self.agents.map(a => a.to_json())),
    "activeSessions": Json::number(self.active_sessions.to_double()),
  })
}

///|
/// 某个频道在指定 `serverSeq` 时刻的状态快照（对应 AHP `Snapshot`）。
#derive(Eq, Debug)
pub(all) struct Snapshot {
  resource : String
  state : Json
  from_seq : Int64
}

///|
pub fn Snapshot::to_json(self : Snapshot) -> Json {
  Json::object({
    "resource": Json::string(self.resource),
    "state": self.state,
    "fromSeq": Json::number(self.from_seq.to_double()),
  })
}

///|
/// `initialize` 握手返回结果（对应 AHP `InitializeResult`）。
#derive(Eq, Debug)
pub(all) struct InitializeResult {
  protocol_version : String
  server_seq : Int64
  server_info : ServerInfo
  snapshots : Array[Snapshot]
  default_directory : String?
  path_style : String?
}

///|
pub fn InitializeResult::to_json(self : InitializeResult) -> Json {
  let obj : Map[String, Json] = {
    "protocolVersion": Json::string(self.protocol_version),
    "serverSeq": Json::number(self.server_seq.to_double()),
    "serverInfo": self.server_info.to_json(),
    "snapshots": Json::array(self.snapshots.map(s => s.to_json())),
  }
  if self.default_directory is Some(dir) {
    obj["defaultDirectory"] = Json::string(dir)
  }
  if self.path_style is Some(style) {
    obj["environment"] = Json::object({ "pathStyle": Json::string(style) })
  }
  Json::object(obj)
}
