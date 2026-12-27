///|
/// ACP 反向工具权限请求（`session/request_permission`）与 AHP 用户审批（`chat/toolCallConfirmed`）的双向闭环。
///
/// 流程：
/// 1. ACP 子进程发来 JSON-RPC 请求 `session/request_permission`，读循环调用 `route_acp_permission`；
/// 2. `handle_acp_permission` 向 VS Code 广播带 `options` 的 `chat/toolCallReady`（使会话状态切为 `InputNeeded`），
///    并在单次队列 `PendingPermission.reply` 上挂起等待；
/// 3. 用户在 VS Code 点击 Allow / Deny 后，客户端发来 `dispatchAction(chat/toolCallConfirmed)`；
/// 4. `handle_tool_call_confirmed` 将选中的 `optionId` 写入 `reply` 队列唤醒步骤 2，把结果作为 JSON-RPC 回包送回 ACP 子进程。

///|
async fn AhpHost::route_acp_permission(
  self : AhpHost,
  req : @acp.PermissionRequest,
) -> @acp.PermissionOutcome {
  guard self.acp_session_to_chat.get(req.session_id) is Some(chat_uri) else {
    return @acp.PermissionOutcome::Cancelled
  }
  guard self.chats.get(chat_uri) is Some(chat) else {
    return @acp.PermissionOutcome::Cancelled
  }
  guard chat.acp_session is Some(acp_sess) else {
    return @acp.PermissionOutcome::Cancelled
  }
  self.handle_acp_permission(chat_uri, chat, acp_sess, req)
}

///|
/// 响应 ACP 反向请求 `session/request_permission`：向 VS Code 弹出审批卡片并挂起等待用户决定。
async fn AhpHost::handle_acp_permission(
  self : AhpHost,
  chat_uri : String,
  chat : ChatRecord,
  acp_sess : AcpChatSession,
  req : @acp.PermissionRequest,
) -> @acp.PermissionOutcome {
  guard chat.state.active_turn is Some(active) else {
    return @acp.PermissionOutcome::Cancelled
  }
  let turn_id = active.id
  acp_sess.markdown_part_id = None
  acp_sess.reasoning_part_id = None
  acp_sess.tool_titles[req.tool_call_id] = req.title
  if format_tool_json(req.raw_input) is Some(inp) {
    acp_sess.tool_inputs[req.tool_call_id] = inp
  }

  self.ensure_tool_started(
    chat_uri,
    acp_sess,
    turn_id,
    req.tool_call_id,
    req.tool_name.unwrap_or(req.tool_call_id),
    req.title,
  )

  let ahp_options : Array[Json] = req.options.map(opt => {
    let kind = if opt.kind.has_prefix("allow") { "approve" } else { "deny" }
    Json::object({
      "id": Json::string(opt.option_id),
      "label": Json::string(opt.name),
      "kind": Json::string(kind),
    })
  })
  self.apply_and_broadcast_action(
    chat_uri,
    @ahp.action_chat_tool_call_ready(
      turn_id,
      req.tool_call_id,
      req.title,
      tool_input?=acp_sess.tool_inputs.get(req.tool_call_id),
      options=ahp_options,
    ),
  )
  self.sync_chat_summary(chat)

  let reply : @aqueue.Queue[@acp.PermissionOutcome] = @aqueue.Queue(
    kind=Unbounded,
  )
  acp_sess.pending_permissions[req.tool_call_id] = PendingPermission::{
    turn_id,
    options: req.options,
    reply,
  }
  reply.get()
}

///|
/// 从用户提交的 `selectedOptionId` 或 `approved` 布尔值中解析出对应的 ACP `optionId`。
fn resolve_permission_option_id(
  action_obj : Map[String, Json],
  approved : Bool,
  options : Array[@acp.PermissionOption],
) -> String? {
  if action_obj.get("selectedOptionId") is Some(String(id)) {
    return Some(id)
  }
  for opt in options {
    if opt.kind.has_prefix("allow") == approved {
      return Some(opt.option_id)
    }
  }
  None
}

///|
/// 处理客户端通过 `dispatchAction(chat/toolCallConfirmed)` 提交的权限审批决定。
async fn AhpHost::handle_tool_call_confirmed(
  self : AhpHost,
  chat : ChatRecord,
  action_obj : Map[String, Json],
  raw_action : Json,
  origin : @ahp.ActionOrigin,
) -> Unit {
  guard chat.acp_session is Some(acp_sess) else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="no active ACP session for tool confirmation",
    )
    return
  }
  guard action_obj.get("toolCallId") is Some(String(tool_call_id)) else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="missing toolCallId",
    )
    return
  }
  guard acp_sess.pending_permissions.get(tool_call_id) is Some(pending) else {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="permission request is not pending",
    )
    return
  }
  if action_obj.get("turnId") is Some(String(tid)) && tid != pending.turn_id {
    self.broadcast_action(
      chat.resource,
      raw_action,
      origin~,
      rejection_reason="turnId does not match pending permission request",
    )
    return
  }

  let approved = action_obj.get("approved") is Some(True)
  let selected_id = resolve_permission_option_id(
    action_obj,
    approved,
    pending.options,
  )

  acp_sess.pending_permissions.remove(tool_call_id)
  if approved {
    acp_sess.running_tools.insert(tool_call_id)
  }
  self.apply_and_broadcast_action(chat.resource, raw_action, origin~)
  self.sync_chat_summary(chat)

  let outcome = match selected_id {
    Some(id) => @acp.PermissionOutcome::Selected(id)
    None => @acp.PermissionOutcome::Cancelled
  }
  let _ = pending.reply.try_put(outcome)
}
