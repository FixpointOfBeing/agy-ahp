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
pub fn action_root_agents_changed(agents : Array[AgentInfo]) -> Json {
  Json::object({
    "type": Json::string("root/agentsChanged"),
    "agents": Json::array(agents.map(a => a.to_json())),
  })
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
pub fn action_session_title_changed(title : String) -> Json {
  Json::object({
    "type": Json::string("session/titleChanged"),
    "title": Json::string(title),
  })
}

///|
pub fn action_chat_response_part(turn_id : String, part : ResponsePart) -> Json {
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
pub fn action_chat_reasoning(
  turn_id : String,
  part_id : String,
  content : String,
) -> Json {
  Json::object({
    "type": Json::string("chat/reasoning"),
    "turnId": Json::string(turn_id),
    "partId": Json::string(part_id),
    "content": Json::string(content),
  })
}

///|
pub fn action_chat_tool_call_start(
  turn_id : String,
  tool_call_id : String,
  tool_name : String,
  display_name : String,
) -> Json {
  Json::object({
    "type": Json::string("chat/toolCallStart"),
    "turnId": Json::string(turn_id),
    "toolCallId": Json::string(tool_call_id),
    "toolName": Json::string(tool_name),
    "displayName": Json::string(display_name),
    "intention": Json::string(display_name),
  })
}

///|
pub fn action_chat_tool_call_ready(
  turn_id : String,
  tool_call_id : String,
  invocation_message : String,
  tool_input? : String,
  confirmed? : String,
  options? : Array[Json],
) -> Json {
  let obj : Map[String, Json] = {
    "type": Json::string("chat/toolCallReady"),
    "turnId": Json::string(turn_id),
    "toolCallId": Json::string(tool_call_id),
    "invocationMessage": Json::string(invocation_message),
  }
  if tool_input is Some(input) {
    obj["toolInput"] = Json::string(input)
  }
  if confirmed is Some(c) {
    obj["confirmed"] = Json::string(c)
  }
  if options is Some(opts) {
    obj["options"] = Json::array(opts)
  }
  Json::object(obj)
}

///|
pub fn action_chat_tool_call_complete(
  turn_id : String,
  tool_call_id : String,
  success : Bool,
  past_tense_message : String,
  output_text? : String,
) -> Json {
  let result_obj : Map[String, Json] = {
    "success": Json::boolean(success),
    "pastTenseMessage": Json::string(past_tense_message),
  }
  if output_text is Some(text) && text.length() > 0 {
    result_obj["content"] = Json::array([
      Json::object({ "type": Json::string("text"), "text": Json::string(text) }),
    ])
  }
  Json::object({
    "type": Json::string("chat/toolCallComplete"),
    "turnId": Json::string(turn_id),
    "toolCallId": Json::string(tool_call_id),
    "result": Json::object(result_obj),
  })
}

///|
pub fn action_chat_usage(
  turn_id : String,
  input_tokens? : Int64,
  output_tokens? : Int64,
  used? : Int64,
  size? : Int64,
) -> Json {
  let usage : Map[String, Json] = Map([])
  if input_tokens is Some(v) {
    usage["inputTokens"] = Json::number(v.to_double())
  }
  if output_tokens is Some(v) {
    usage["outputTokens"] = Json::number(v.to_double())
  }
  if used is Some(_) || size is Some(_) {
    let ctx : Map[String, Json] = Map([])
    if used is Some(u) {
      ctx["used"] = Json::number(u.to_double())
    }
    if size is Some(s) {
      ctx["size"] = Json::number(s.to_double())
    }
    usage["_meta"] = Json::object({ "acpContext": Json::object(ctx) })
  }
  Json::object({
    "type": Json::string("chat/usage"),
    "turnId": Json::string(turn_id),
    "usage": Json::object(usage),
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

///|
pub fn action_chat_error(
  turn_id : String,
  duration : Int64,
  error_type : String,
  message : String,
) -> Json {
  let part = Json::object({
    "kind": Json::string("error"),
    "error": Json::object({
      "errorType": Json::string(error_type),
      "message": Json::string(message),
    }),
    "resumable": Json::boolean(false),
  })
  Json::object({
    "type": Json::string("chat/error"),
    "turnId": Json::string(turn_id),
    "duration": Json::number(duration.to_double()),
    "part": part,
  })
}
