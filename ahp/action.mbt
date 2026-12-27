///|
/// 标识发起乐观写入（`dispatchAction`）的客户端与序号（对应 AHP `ActionOrigin`）。
#derive(Eq, Debug)
pub(all) struct ActionOrigin {
  client_id : String
  client_seq : Int64
}

///|
pub fn ActionOrigin::to_json(self : ActionOrigin) -> Json {
  Json::object({
    "clientId": Json::string(self.client_id),
    "clientSeq": Json::number(self.client_seq.to_double()),
  })
}

///|
/// 服务端通过 `action` 通知广播的状态变更信封（对应 AHP `ActionEnvelope`）。
#derive(Eq, Debug)
pub(all) struct ActionEnvelope {
  channel : String
  action : Json
  server_seq : Int64
  origin : ActionOrigin?
  rejection_reason : String?
}

///|
pub fn ActionEnvelope::to_json(self : ActionEnvelope) -> Json {
  let obj : Map[String, Json] = {
    "channel": Json::string(self.channel),
    "action": self.action,
    "serverSeq": Json::number(self.server_seq.to_double()),
  }
  if self.origin is Some(orig) {
    obj["origin"] = orig.to_json()
  }
  if self.rejection_reason is Some(reason) {
    obj["rejectionReason"] = Json::string(reason)
  }
  Json::object(obj)
}

///|
pub fn action_root_active_sessions_changed(active_sessions : Int) -> Json {
  Json::object({
    "type": Json::string("root/activeSessionsChanged"),
    "activeSessions": Json::number(active_sessions.to_double()),
  })
}

///|
pub fn action_session_chat_updated(chat : String, changes : Json) -> Json {
  Json::object({
    "type": Json::string("session/chatUpdated"),
    "chat": Json::string(chat),
    "changes": changes,
  })
}

///|
pub fn action_chat_response_part(turn_id : String, part : MarkdownPart) -> Json {
  Json::object({
    "type": Json::string("chat/responsePart"),
    "turnId": Json::string(turn_id),
    "part": part.to_json(),
  })
}

///|
pub fn action_chat_delta(
  turn_id : String,
  part_id : String,
  content : String,
) -> Json {
  Json::object({
    "type": Json::string("chat/delta"),
    "turnId": Json::string(turn_id),
    "partId": Json::string(part_id),
    "content": Json::string(content),
  })
}

///|
pub fn action_chat_turn_complete(turn_id : String, duration : Int64) -> Json {
  Json::object({
    "type": Json::string("chat/turnComplete"),
    "turnId": Json::string(turn_id),
    "duration": Json::number(duration.to_double()),
  })
}

///|
pub fn action_chat_turn_cancelled(turn_id : String, duration : Int64) -> Json {
  Json::object({
    "type": Json::string("chat/turnCancelled"),
    "turnId": Json::string(turn_id),
    "duration": Json::number(duration.to_double()),
  })
}
