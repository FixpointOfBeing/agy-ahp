///|
/// 将共享 ACP 子进程的 `session/update`、`session/request_permission` 与 `session/prompt`
/// 直接桥接到 `@ahp_host.TurnContext`（所有工具防重与权限挂起队列均复用 `TurnContext`）。

///|
async fn AcpBridge::route_acp_update(
  self : AcpBridge,
  note : @acp.SessionNotification,
) -> Unit {
  guard self.host_ref is Some(host) else { return }
  guard self.chat_by_acp_id.get(note.session_id) is Some(chat_uri) else {
    return
  }
  guard self.sessions_by_chat.get(chat_uri) is Some(acp_sess) else { return }

  if note.update is @acp.SessionUpdate::SessionInfoUpdate(Some(title)) {
    host.update_chat_and_session_title(chat_uri, title)
    return
  }
  if note.update is @acp.SessionUpdate::CurrentModeUpdate(mode_id) {
    host.notify_session_config_changed(
      chat_uri,
      Json::object({ "mode": Json::string(mode_id) }),
    )
    return
  }
  if note.update is @acp.SessionUpdate::ConfigOptionUpdate(opts) {
    self.sync_config_options_update(host, acp_sess, chat_uri, opts)
    return
  }

  guard host.active_turn_context(chat_uri) is Some(ctx) else { return }

  match note.update {
    AgentMessageChunk(text) => ctx.emit_markdown(text)
    AgentThoughtChunk(text) => ctx.emit_reasoning(text)
    ToolCall(ev) => {
      let title = ev.title.unwrap_or(ev.tool_call_id)
      let tool_name = ev.tool_name.unwrap_or(ev.tool_call_id)
      acp_sess.tool_titles[ev.tool_call_id] = title
      if format_tool_json(ev.raw_input) is Some(inp) {
        acp_sess.tool_inputs[ev.tool_call_id] = inp
      }
      ctx.start_tool(ev.tool_call_id, tool_name, title)
      // status == "pending" 时可能紧随 session/request_permission，只发 Start 不发 Ready
      let is_executing_or_done = ev.status == Some("in_progress") ||
        ev.status == Some("completed") ||
        ev.status == Some("failed")
      if is_executing_or_done {
        ctx.mark_tool_running(
          ev.tool_call_id,
          tool_name,
          title,
          tool_input?=acp_sess.tool_inputs.get(ev.tool_call_id),
        )
      }
      if ev.status == Some("completed") || ev.status == Some("failed") {
        ctx.complete_tool(
          ev.tool_call_id,
          ev.status == Some("completed"),
          title,
          output_text?=format_tool_json(ev.raw_output),
        )
        acp_sess.tool_titles.remove(ev.tool_call_id)
        acp_sess.tool_inputs.remove(ev.tool_call_id)
      }
    }
    ToolCallUpdate(ev) => {
      if ev.title is Some(t) {
        acp_sess.tool_titles[ev.tool_call_id] = t
      }
      if format_tool_json(ev.raw_input) is Some(inp) {
        acp_sess.tool_inputs[ev.tool_call_id] = inp
      }
      let title = acp_sess.tool_titles
        .get(ev.tool_call_id)
        .unwrap_or(ev.tool_call_id)
      let tool_name = ev.tool_name.unwrap_or(ev.tool_call_id)
      ctx.start_tool(ev.tool_call_id, tool_name, title)
      if ev.status == Some("in_progress") {
        ctx.mark_tool_running(
          ev.tool_call_id,
          tool_name,
          title,
          tool_input?=acp_sess.tool_inputs.get(ev.tool_call_id),
        )
      } else if ev.status == Some("completed") || ev.status == Some("failed") {
        ctx.complete_tool(
          ev.tool_call_id,
          ev.status == Some("completed"),
          title,
          output_text?=format_tool_json(ev.raw_output),
        )
        acp_sess.tool_titles.remove(ev.tool_call_id)
        acp_sess.tool_inputs.remove(ev.tool_call_id)
      }
    }
    UsageUpdate(u) => {
      if u.used is Some(v) {
        acp_sess.context_used = Some(v)
      }
      if u.size is Some(v) {
        acp_sess.context_size = Some(v)
        self.update_model_context_window(host, acp_sess.current_model_id, v)
      }
      if u.input_tokens is Some(v) {
        acp_sess.total_input_tokens += v
      }
      if u.output_tokens is Some(v) {
        acp_sess.total_output_tokens += v
      }
      acp_sess.usage_updates += 1
      ctx.emit_usage(
        input_tokens?=u.input_tokens,
        output_tokens?=u.output_tokens,
        used?=u.used,
        size?=u.size,
      )
    }
    _ => ()
  }
}

///|
async fn AcpBridge::route_acp_permission(
  self : AcpBridge,
  req : @acp.PermissionRequest,
) -> @acp.PermissionOutcome {
  guard self.host_ref is Some(host) else {
    return @acp.PermissionOutcome::Cancelled
  }
  guard self.chat_by_acp_id.get(req.session_id) is Some(chat_uri) else {
    return @acp.PermissionOutcome::Cancelled
  }
  guard self.sessions_by_chat.get(chat_uri) is Some(acp_sess) else {
    return @acp.PermissionOutcome::Cancelled
  }
  guard host.active_turn_context(chat_uri) is Some(ctx) else {
    return @acp.PermissionOutcome::Cancelled
  }

  acp_sess.tool_titles[req.tool_call_id] = req.title
  if format_tool_json(req.raw_input) is Some(inp) {
    acp_sess.tool_inputs[req.tool_call_id] = inp
  }
  let choices : Array[@ahp_host.PermissionChoice] = req.options.map(opt => @ahp_host.PermissionChoice::{
    id: opt.option_id,
    label: opt.name,
    is_approve: opt.kind.has_prefix("allow") || opt.kind.has_prefix("approve"),
  })

  let decision = ctx.request_tool_approval(
    req.tool_call_id,
    req.tool_name.unwrap_or(req.tool_call_id),
    req.title,
    choices,
    tool_input?=acp_sess.tool_inputs.get(req.tool_call_id),
  )
  match decision {
    Approved(Some(id)) | Denied(Some(id)) =>
      @acp.PermissionOutcome::Selected(id)
    _ => @acp.PermissionOutcome::Cancelled
  }
}

///|
async fn AcpBridge::run_turn(
  self : AcpBridge,
  ctx : @ahp_host.TurnContext,
  req : @ahp_host.TurnRequest,
) -> Unit {
  guard self.sessions_by_chat.get(req.chat_channel) is Some(acp_sess) else {
    ctx.fail("acp_error", "no ACP session bound to chat")
    return
  }
  match match_builtin_command(req.text) {
    Some("context") => {
      ctx.emit_markdown(format_context_markdown(acp_sess))
      ctx.complete()
      return
    }
    Some("quota") => {
      ctx.emit_reasoning(
        "Querying account quota via `\{self.command} usage --json`...",
      )
      let md = self.run_quota_command()
      ctx.emit_markdown(md)
      ctx.complete()
      return
    }
    _ => ()
  }
  self.switch_model_if_needed(acp_sess, req.model_id)

  let prompt_result : Result[String, Error] = Ok(
    acp_sess.client.prompt(acp_sess.acp_session_id, req.text),
  ) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      Err(err)
    }
  }

  match prompt_result {
    Ok("cancelled") => ctx.cancel()
    Ok(_) => ctx.complete()
    Err(err) => ctx.fail("acp_error", format_bridge_error(err))
  }
}
