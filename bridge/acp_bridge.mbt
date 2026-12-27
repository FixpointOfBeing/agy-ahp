///|
/// 一条等待 VS Code 用户在界面点击“批准/拒绝”的 ACP 工具权限请求。
priv struct PendingPermission {
  turn_id : String
  options : Array[@acp.PermissionOption]
  // 单次通信队列（类似 Rust 的 oneshot::Sender<PermissionOutcome>）
  reply : @aqueue.Queue[@acp.PermissionOutcome]
}

///|
/// 绑定到单个 `ahp-chat:` 频道的活跃 ACP v1 子进程会话状态。
priv struct AcpChatSession {
  client : @acp.AcpClient
  mut acp_session_id : String
  mut markdown_part : @ahp.MarkdownPart?
  mut reasoning_part : @ahp.ReasoningPart?
  mut model_config_id : String?
  tool_titles : Map[String, String]
  started_tools : Set[String]
  pending_permissions : Map[String, PendingPermission]
}

///|
fn AcpChatSession::close_permissions(self : AcpChatSession) -> Unit {
  for _, pending in self.pending_permissions {
    let _ = pending.reply.try_put(@acp.PermissionOutcome::Cancelled) catch {
      _ => false
    }
  }
  self.pending_permissions.clear()
}

///|
fn AcpChatSession::close(self : AcpChatSession) -> Unit {
  self.close_permissions()
  self.client.close()
}

///|
fn AhpHost::close_all_acp(self : AhpHost) -> Unit {
  for _, chat in self.chats {
    if chat.acp_session is Some(acp_sess) {
      acp_sess.close()
      chat.acp_session = None
    }
  }
}

///|
/// 将 `file:///path/to/dir` 转换为本地文件路径 `/path/to/dir`。
fn file_uri_to_path(uri : String) -> String {
  if uri.has_prefix("file://") {
    uri[7:].to_owned()
  } else {
    uri
  }
}

///|
fn format_tool_json(json : Json?) -> String? {
  match json {
    None | Some(Null) => None
    Some(String(s)) => Some(s)
    Some(other) => Some(other.stringify())
  }
}

///|
/// 从 ACP `session/new` 返回的 `configOptions` 或旧式 `models` 刷新根频道模型目录并广播 `root/agentsChanged`。
async fn AhpHost::refresh_models_from_acp(
  self : AhpHost,
  provider : String,
  acp_sess : AcpChatSession,
  sess_res : @acp.NewSessionResult,
) -> Unit {
  let discovered : Array[@ahp.SessionModelInfo] = []

  // 优先读取新式 configOptions 中 category == "model" 的选项
  for opt in sess_res.config_options {
    if opt.category == Some("model") || opt.id == "model" {
      acp_sess.model_config_id = Some(opt.id)
      for choice in opt.options {
        discovered.push(@ahp.SessionModelInfo::{
          id: choice.value,
          provider,
          name: choice.name,
        })
      }
      break
    }
  }

  // 回退读取旧式 models.availableModels（兼容只返回 models 的 ACP Agent）
  if discovered.length() == 0 {
    for m in sess_res.models {
      discovered.push(@ahp.SessionModelInfo::{ id: m.id, provider, name: m.name })
    }
  }

  if discovered.length() == 0 {
    return
  }

  for i = 0; i < self.root_state.agents.length(); i = i + 1 {
    let agent = self.root_state.agents[i]
    if agent.provider == provider {
      self.root_state.agents[i] = @ahp.AgentInfo::{
        provider: agent.provider,
        display_name: agent.display_name,
        description: agent.description,
        models: discovered,
      }
      self.broadcast_action(
        @ahp.root_channel,
        @ahp.action_root_agents_changed(self.root_state.agents),
      )
      break
    }
  }
}

///|
/// 启动 ACP v1 子进程并完成 `initialize` →（可选）`authenticate` → `session/new`。
async fn AhpHost::start_acp_session(
  self : AhpHost,
  group : @async.TaskGroup[Unit],
  chat : ChatRecord,
  provider : String,
  command : String,
  args : Array[String],
  auth_method : String?,
  cwd : String,
) -> AcpChatSession {
  self.log("[acp] spawning \{command} (cwd=\{cwd})")
  let client = @acp.AcpClient::spawn(
    group,
    command,
    args,
    cwd=cwd,
    on_stderr=line => self.log("[acp stderr] \{line.trim()}"),
  )
  // `errdefer`：后续握手或建会话任一步失败/取消时自动关闭子进程，成功返回则不触发
  errdefer client.close()

  let acp_sess = AcpChatSession::{
    client,
    acp_session_id: "",
    markdown_part: None,
    reasoning_part: None,
    model_config_id: None,
    tool_titles: {},
    started_tools: Set([]),
    pending_permissions: {},
  }
  let chat_uri = chat.resource

  // 启动 ACP 收消息循环，将 session/update 与 session/request_permission 桥接到 AHP
  group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    client.run(
      on_update=async fn(note) {
        self.handle_acp_update(chat_uri, acp_sess, note)
      },
      on_permission=async fn(req) {
        self.handle_acp_permission(chat_uri, acp_sess, req)
      },
    )
  })

  let init_res = client.initialize()

  // 若 Agent 声明了 authMethods（如 agy acp 的 oauth-personal），先调用 authenticate
  if init_res.auth_methods.length() > 0 {
    let chosen_auth = match auth_method {
      Some(m) => m
      None => init_res.auth_methods[0].id
    }
    self.log("[acp] authenticating with method '\{chosen_auth}'")
    client.authenticate(chosen_auth)
  }

  let sess_res = client.new_session(cwd)
  self.log("[acp] session ready: \{sess_res.session_id}")
  acp_sess.acp_session_id = sess_res.session_id
  chat.acp_session = Some(acp_sess)
  self.refresh_models_from_acp(provider, acp_sess, sess_res)
  acp_sess
}

///|
/// 将单条 ACP `session/update` 实时翻译并广播为对应的 AHP `chat/*` 动作。
async fn AhpHost::handle_acp_update(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  note : @acp.SessionNotification,
) -> Unit {
  guard self.chats.get(chat_uri) is Some(chat) else { return }

  // 标题更新不依赖 activeTurn
  if note.update is @acp.SessionUpdate::SessionInfoUpdate(Some(title)) {
    chat.state.title = title
    if self.sessions.get(chat.session_resource) is Some(session) {
      session.state.title = title
      self.broadcast_action(
        session.resource,
        @ahp.action_session_title_changed(title),
      )
    }
    self.sync_chat_summary(chat)
    return
  }

  guard chat.state.active_turn is Some(active) else { return }
  let turn_id = active.id

  match note.update {
    AgentMessageChunk(text) => {
      acp_sess.reasoning_part = None
      let part = match acp_sess.markdown_part {
        Some(existing) => existing
        None => {
          let part_id = "part-\{self.next_part_seq}"
          self.next_part_seq += 1
          let created = @ahp.MarkdownPart::{ id: part_id, content: "" }
          acp_sess.markdown_part = Some(created)
          active.response_parts.push(@ahp.ResponsePart::Markdown(created))
          self.broadcast_action(
            chat_uri,
            @ahp.action_chat_response_part(
              turn_id,
              @ahp.ResponsePart::Markdown(created),
            ),
          )
          created
        }
      }
      part.content = part.content + text
      self.broadcast_action(
        chat_uri,
        @ahp.action_chat_delta(turn_id, part.id, text),
      )
    }
    AgentThoughtChunk(text) => {
      acp_sess.markdown_part = None
      let part = match acp_sess.reasoning_part {
        Some(existing) => existing
        None => {
          let part_id = "thought-\{self.next_part_seq}"
          self.next_part_seq += 1
          let created = @ahp.ReasoningPart::{ id: part_id, content: "" }
          acp_sess.reasoning_part = Some(created)
          active.response_parts.push(@ahp.ResponsePart::Reasoning(created))
          self.broadcast_action(
            chat_uri,
            @ahp.action_chat_response_part(
              turn_id,
              @ahp.ResponsePart::Reasoning(created),
            ),
          )
          created
        }
      }
      part.content = part.content + text
      self.broadcast_action(
        chat_uri,
        @ahp.action_chat_reasoning(turn_id, part.id, text),
      )
    }
    ToolCall(ev) => {
      acp_sess.markdown_part = None
      acp_sess.reasoning_part = None
      let title = ev.title.unwrap_or(ev.tool_call_id)
      acp_sess.tool_titles[ev.tool_call_id] = title
      if !acp_sess.started_tools.contains(ev.tool_call_id) {
        acp_sess.started_tools.insert(ev.tool_call_id)
        self.broadcast_action(
          chat_uri,
          @ahp.action_chat_tool_call_start(
            turn_id,
            ev.tool_call_id,
            ev.tool_name.unwrap_or(ev.tool_call_id),
            title,
          ),
        )
      }
      let tool_input = format_tool_json(ev.raw_input)
      if ev.status == Some("in_progress") ||
        ev.status == Some("completed") ||
        ev.status == Some("failed") ||
        tool_input is Some(_) {
        self.broadcast_action(
          chat_uri,
          @ahp.action_chat_tool_call_ready(
            turn_id,
            ev.tool_call_id,
            title,
            tool_input?,
            confirmed="not-needed",
          ),
        )
      }
      if ev.status == Some("completed") || ev.status == Some("failed") {
        let ok = ev.status == Some("completed")
        self.broadcast_action(
          chat_uri,
          @ahp.action_chat_tool_call_complete(
            turn_id,
            ev.tool_call_id,
            ok,
            title,
            output_text?=format_tool_json(ev.raw_output),
          ),
        )
      }
    }
    ToolCallUpdate(ev) => {
      if ev.title is Some(t) {
        acp_sess.tool_titles[ev.tool_call_id] = t
      }
      let title = acp_sess.tool_titles
        .get(ev.tool_call_id)
        .unwrap_or(ev.tool_call_id)
      if !acp_sess.started_tools.contains(ev.tool_call_id) {
        acp_sess.started_tools.insert(ev.tool_call_id)
        self.broadcast_action(
          chat_uri,
          @ahp.action_chat_tool_call_start(
            turn_id,
            ev.tool_call_id,
            ev.tool_name.unwrap_or(ev.tool_call_id),
            title,
          ),
        )
      }
      let tool_input = format_tool_json(ev.raw_input)
      if ev.status == Some("in_progress") {
        self.broadcast_action(
          chat_uri,
          @ahp.action_chat_tool_call_ready(
            turn_id,
            ev.tool_call_id,
            title,
            tool_input?,
            confirmed="not-needed",
          ),
        )
      } else if ev.status == Some("completed") || ev.status == Some("failed") {
        let ok = ev.status == Some("completed")
        self.broadcast_action(
          chat_uri,
          @ahp.action_chat_tool_call_complete(
            turn_id,
            ev.tool_call_id,
            ok,
            title,
            output_text?=format_tool_json(ev.raw_output),
          ),
        )
      }
    }
    UsageUpdate(u) =>
      self.broadcast_action(
        chat_uri,
        @ahp.action_chat_usage(
          turn_id,
          input_tokens?=u.input_tokens,
          output_tokens?=u.output_tokens,
          used?=u.used,
          size?=u.size,
        ),
      )
    _ => ()
  }
}

///|
/// 响应 ACP 反向请求 `session/request_permission`：向 VS Code 弹出审批卡片并挂起等待用户决定。
async fn AhpHost::handle_acp_permission(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  req : @acp.PermissionRequest,
) -> @acp.PermissionOutcome {
  guard self.chats.get(chat_uri) is Some(chat) else {
    return @acp.PermissionOutcome::Cancelled
  }
  guard chat.state.active_turn is Some(active) else {
    return @acp.PermissionOutcome::Cancelled
  }
  let turn_id = active.id
  acp_sess.markdown_part = None
  acp_sess.reasoning_part = None
  acp_sess.tool_titles[req.tool_call_id] = req.title

  if !acp_sess.started_tools.contains(req.tool_call_id) {
    acp_sess.started_tools.insert(req.tool_call_id)
    self.broadcast_action(
      chat_uri,
      @ahp.action_chat_tool_call_start(
        turn_id,
        req.tool_call_id,
        req.tool_name.unwrap_or(req.tool_call_id),
        req.title,
      ),
    )
  }

  let ahp_options : Array[Json] = req.options.map(opt => {
    let kind = if opt.kind.has_prefix("allow") { "approve" } else { "deny" }
    Json::object({
      "id": Json::string(opt.option_id),
      "label": Json::string(opt.name),
      "kind": Json::string(kind),
    })
  })
  self.broadcast_action(
    chat_uri,
    @ahp.action_chat_tool_call_ready(
      turn_id,
      req.tool_call_id,
      req.title,
      tool_input?=format_tool_json(req.raw_input),
      options=ahp_options,
    ),
  )

  chat.state.status = @ahp.with_activity_status(
    chat.state.status,
    @ahp.status_input_needed,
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
  let selected_id : String? = match action_obj.get("selectedOptionId") {
    Some(String(id)) => Some(id)
    _ => {
      let mut fallback : String? = None
      for opt in pending.options {
        let is_allow = opt.kind.has_prefix("allow")
        if is_allow == approved {
          fallback = Some(opt.option_id)
          break
        }
      }
      fallback
    }
  }

  acp_sess.pending_permissions.remove(tool_call_id)
  chat.state.status = @ahp.with_activity_status(
    chat.state.status,
    @ahp.status_in_progress,
  )
  self.broadcast_action(chat.resource, raw_action, origin~)
  self.sync_chat_summary(chat)

  let outcome = match selected_id {
    Some(id) => @acp.PermissionOutcome::Selected(id)
    None => @acp.PermissionOutcome::Cancelled
  }
  let _ = pending.reply.try_put(outcome)
}

///|
/// 通过真实 ACP v1 会话执行一轮对话，并将流式结果、取消或错误映射回 AHP。
async fn AhpHost::run_acp_prompt(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  turn_id : String,
  user_text : String,
  requested_model : String?,
  started_ms : Int64,
) -> Unit {
  acp_sess.markdown_part = None
  acp_sess.reasoning_part = None

  // 若用户在 VS Code 模型选择器里指定了非默认模型，先通知 ACP 切换模型
  if requested_model is Some(model_id) && model_id != "default" {
    match acp_sess.model_config_id {
      Some(cfg_id) => {
        let _ = acp_sess.client.set_config_option(
          acp_sess.acp_session_id,
          cfg_id,
          model_id,
        ) catch {
          err => {
            if @async.is_being_cancelled() {
              raise err
            }
            self.log("[acp] set_config_option(model=\{model_id}) failed: \{err}")
            []
          }
        }
      }
      None =>
        acp_sess.client.set_model(acp_sess.acp_session_id, model_id) catch {
          err => {
            if @async.is_being_cancelled() {
              raise err
            }
            self.log("[acp] set_model(\{model_id}) failed: \{err}")
          }
        }
    }
  }

  let prompt_result : Result[String, Error] = try {
    Ok(acp_sess.client.prompt(acp_sess.acp_session_id, user_text))
  } catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      Err(err)
    }
  }

  acp_sess.markdown_part = None
  acp_sess.reasoning_part = None

  if !self.is_turn_active(chat_uri, turn_id) {
    return
  }
  let elapsed = now_ms() - started_ms
  let duration = if elapsed < 0 { 0L } else { elapsed }
  guard self.chats.get(chat_uri) is Some(chat) else { return }

  match prompt_result {
    Ok(stop_reason) =>
      if stop_reason == "cancelled" {
        if finalize_active_turn(
            chat,
            turn_id,
            @ahp.TurnState::Cancelled,
            duration,
          ) {
          self.broadcast_action(
            chat_uri,
            @ahp.action_chat_turn_cancelled(turn_id, duration),
          )
          self.sync_chat_summary(chat)
        }
      } else if finalize_active_turn(
          chat,
          turn_id,
          @ahp.TurnState::Complete,
          duration,
        ) {
        self.broadcast_action(
          chat_uri,
          @ahp.action_chat_turn_complete(turn_id, duration),
        )
        self.sync_chat_summary(chat)
      }
    Err(err) => {
      let msg = "\{err}"
      if finalize_active_turn(chat, turn_id, @ahp.TurnState::Error, duration) {
        chat.state.status = @ahp.with_activity_status(
          chat.state.status,
          @ahp.status_error,
        )
        self.broadcast_action(
          chat_uri,
          @ahp.action_chat_error(turn_id, duration, "acp_error", msg),
        )
        self.sync_chat_summary(chat)
      }
    }
  }
}
