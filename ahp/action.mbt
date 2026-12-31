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
pub fn action_root_active_sessions_changed(active_sessions : Int32) -> Json {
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

///|
/// 客户端动作构造器：发起新 Turn（`chat/turnStarted`）。
pub fn action_chat_turn_started(
  turn_id : String,
  started_at : String,
  text : String,
  model_id? : String,
  provider? : String,
) -> Json {
  let msg : Map[String, Json] = {
    "text": Json::string(text),
    "origin": Json::object({ "kind": Json::string("user") }),
  }
  if model_id is Some(id) {
    let model_obj : Map[String, Json] = { "id": Json::string(id) }
    if provider is Some(p) {
      model_obj["provider"] = Json::string(p)
    }
    msg["model"] = Json::object(model_obj)
  }
  Json::object({
    "type": Json::string("chat/turnStarted"),
    "turnId": Json::string(turn_id),
    "startedAt": Json::string(started_at),
    "message": Json::object(msg),
  })
}

///|
/// 客户端动作构造器：批准或拒绝工具权限请求（`chat/toolCallConfirmed`）。
pub fn action_chat_tool_call_confirmed(
  turn_id : String,
  tool_call_id : String,
  approved : Bool,
  confirmed~ : String = "user-action",
  selected_option_id? : String,
  reason? : String,
) -> Json {
  let obj : Map[String, Json] = {
    "type": Json::string("chat/toolCallConfirmed"),
    "turnId": Json::string(turn_id),
    "toolCallId": Json::string(tool_call_id),
    "approved": Json::boolean(approved),
    "confirmed": Json::string(confirmed),
  }
  if selected_option_id is Some(opt_id) {
    obj["selectedOptionId"] = Json::string(opt_id)
  }
  if reason is Some(r) {
    obj["reason"] = Json::string(r)
  }
  Json::object(obj)
}

///|
/// 客户端动作构造器：更新会话配置项（`session/configChanged`）。
pub fn action_session_config_changed(config : Json) -> Json {
  Json::object({
    "type": Json::string("session/configChanged"),
    "config": config,
  })
}

///|
/// 客户端动作构造器：更新会话已读标志（`session/isReadChanged`）。
pub fn action_session_is_read_changed(is_read : Bool) -> Json {
  Json::object({
    "type": Json::string("session/isReadChanged"),
    "isRead": Json::boolean(is_read),
  })
}

///|
/// 客户端动作构造器：更新会话归档标志（`session/isArchivedChanged`）。
pub fn action_session_is_archived_changed(is_archived : Bool) -> Json {
  Json::object({
    "type": Json::string("session/isArchivedChanged"),
    "isArchived": Json::boolean(is_archived),
  })
}

///|
/// 客户端动作构造器：更新对话级配置项（`chat/configChanged`，支持会话中途切换 Thinking Level / Mode）。
pub fn action_chat_config_changed(
  config : Json,
  replace~ : Bool = false,
) -> Json {
  let obj : Map[String, Json] = {
    "type": Json::string("chat/configChanged"),
    "config": config,
  }
  if replace {
    obj["replace"] = Json::boolean(true)
  }
  Json::object(obj)
}

///|
/// 客户端动作构造器：更新会话活跃客户端信息（`session/activeClientSet`）。
pub fn action_session_active_client_set(active_client : Json) -> Json {
  Json::object({
    "type": Json::string("session/activeClientSet"),
    "activeClient": active_client,
  })
}

///|
/// 客户端动作构造器：移除指定会话活跃客户端（`session/activeClientRemoved`）。
pub fn action_session_active_client_removed(client_id : String) -> Json {
  Json::object({
    "type": Json::string("session/activeClientRemoved"),
    "clientId": Json::string(client_id),
  })
}

///|
/// 客户端动作构造器：更新对话已读标志（`chat/isReadChanged`）。
pub fn action_chat_is_read_changed(is_read : Bool) -> Json {
  Json::object({
    "type": Json::string("chat/isReadChanged"),
    "isRead": Json::boolean(is_read),
  })
}

///|
/// 客户端动作构造器：更新对话归档标志（`chat/isArchivedChanged`）。
pub fn action_chat_is_archived_changed(is_archived : Bool) -> Json {
  Json::object({
    "type": Json::string("chat/isArchivedChanged"),
    "isArchived": Json::boolean(is_archived),
  })
}

///|
/// 客户端动作构造器：截断对话历史（`chat/truncated`，省略 `turn_id` 时清空全部历史轮次）。
pub fn action_chat_truncated(turn_id? : String) -> Json {
  let obj : Map[String, Json] = { "type": Json::string("chat/truncated") }
  if turn_id is Some(id) {
    obj["turnId"] = Json::string(id)
  }
  Json::object(obj)
}

///|
/// 判断某条 Action 的 `type` 是否允许由客户端通过 `dispatchAction` 发起（对照官方 `types/reducers.ts`）。
pub fn is_client_dispatchable(action_type : String) -> Bool {
  match action_type {
    "root/configChanged"
    | "session/activeClientSet"
    | "session/activeClientRemoved"
    | "session/titleChanged"
    | "session/isReadChanged"
    | "session/isArchivedChanged"
    | "session/configChanged"
    | "chat/turnStarted"
    | "chat/turnCancelled"
    | "chat/toolCallConfirmed"
    | "chat/draftChanged"
    | "chat/isReadChanged"
    | "chat/isArchivedChanged"
    | "chat/configChanged"
    | "chat/truncated" => true
    _ => false
  }
}
