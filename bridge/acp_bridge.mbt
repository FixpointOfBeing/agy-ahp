///|
/// 一条等待 VS Code 用户在界面点击“批准/拒绝”的 ACP 工具权限请求。
priv struct PendingPermission {
  turn_id : String
  options : Array[@acp.PermissionOption]
  // 单次通信队列（类似 Rust 的 oneshot::Sender<PermissionOutcome>）
  reply : @aqueue.Queue[@acp.PermissionOutcome]
}

///|
/// 绑定到单个 `ahp-chat:` 频道的活跃 ACP v1 会话状态（多个 Chat 共享同一个预热好的 `AcpClient` 进程）。
priv struct AcpChatSession {
  client : @acp.AcpClient
  acp_session_id : String
  mut markdown_part_id : String?
  mut reasoning_part_id : String?
  model_config_id : String?
  mut current_model_id : String?
  config_option_ids : Set[String]
  mode_uses_legacy : Bool
  tool_titles : Map[String, String]
  tool_inputs : Map[String, String]
  started_tools : Set[String]
  // 已进入 running 态的工具调用 ID（避免在 pending 抢发或在 toolCallConfirmed 后重复发 toolCallReady）
  running_tools : Set[String]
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
/// 关闭单个会话在 ACP 侧的资源（仅 `session/close`，保留共享常驻 ACP 进程供后续会话复用）。
async fn AhpHost::dispose_acp_chat(self : AhpHost, chat : ChatRecord) -> Unit {
  guard chat.acp_session is Some(acp_sess) else { return }
  chat.acp_session = None
  self.acp_session_to_chat.remove(acp_sess.acp_session_id)
  acp_sess.close_permissions()
  acp_sess.client.close_session(acp_sess.acp_session_id) catch {
    err => if @async.is_being_cancelled() { raise err }
  }
}

///|
/// 服务退出时统一关闭所有挂起权限并终止共享常驻 ACP 子进程。
fn AhpHost::close_all_acp(self : AhpHost) -> Unit {
  for _, chat in self.chats {
    if chat.acp_session is Some(acp_sess) {
      acp_sess.close_permissions()
      chat.acp_session = None
    }
  }
  self.acp_session_to_chat.clear()
  if self.shared_acp is Some(client) {
    client.close()
    self.shared_acp = None
  }
}

///|
/// 将 `file:///...` 或 `vscode-agent-host://<authority>/...` 转换为本地文件路径。
fn file_uri_to_path(uri : String) -> String {
  require_file_uri_path(uri) catch {
    _ => uri
  }
}

///|
/// 将底层 ACP / JSON-RPC 异常格式化为人类可读的错误文本（避免 `@moonjrpc.Failed` 只打印类型名）。
fn format_bridge_error(err : Error) -> String {
  match err {
    @moonjrpc.Failed(f) => "[\{f.code}] \{f.message}"
    @acp.AcpError::ProtocolError(msg) => msg
    other => "\{other}"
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
/// 从 ACP `session/new` 返回的 `configOptions` 或旧式 `models` 提取模型列表与当前模型，
/// 并通过 `root/agentsChanged` 刷新 VS Code 原生模型选择器。
async fn AhpHost::sync_models_from_acp(
  self : AhpHost,
  provider : String,
  sess_res : @acp.NewSessionResult,
) -> (String?, String?) {
  let discovered : Array[@ahp.SessionModelInfo] = []
  let mut model_config_id : String? = None
  let mut current_model_id : String? = None

  // 优先读取新式 configOptions 中 category == "model" 的选项
  for opt in sess_res.config_options {
    if opt.category == Some("model") || opt.id == "model" {
      model_config_id = Some(opt.id)
      if opt.current_value.length() > 0 {
        current_model_id = Some(opt.current_value)
      }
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
    current_model_id = sess_res.current_model_id
    for m in sess_res.models {
      discovered.push(@ahp.SessionModelInfo::{ id: m.id, provider, name: m.name })
    }
  }

  if discovered.length() > 0 {
    let next_agents = self.root_state.agents.copy()
    let mut changed = false
    for i = 0; i < next_agents.length(); i = i + 1 {
      let agent = next_agents[i]
      if agent.provider == provider && agent.models != discovered {
        next_agents[i] = @ahp.AgentInfo::{
          provider: agent.provider,
          display_name: agent.display_name,
          description: agent.description,
          models: discovered,
        }
        changed = true
        break
      }
    }
    if changed {
      self.apply_and_broadcast_action(
        @ahp.root_channel,
        @ahp.action_root_agents_changed(next_agents),
      )
    }
  }
  (model_config_id, current_model_id)
}

///|
/// 将单组枚举型配置项转换为 AHP `SessionConfigPropertySchema` 对象。
fn build_enum_config_property(
  title : String,
  default_value : String?,
  values : Array[String],
  labels : Array[String],
  descriptions : Array[String],
  has_description : Bool,
) -> Json {
  let prop : Map[String, Json] = Map([
    ("type", Json::string("string")),
    ("title", Json::string(title)),
    ("enum", Json::array(values.map(v => Json::string(v)))),
    ("enumLabels", Json::array(labels.map(l => Json::string(l)))),
    ("sessionMutable", Json::boolean(true)),
  ])
  if default_value is Some(def) && def.length() > 0 {
    prop["default"] = Json::string(def)
  }
  if has_description {
    prop["enumDescriptions"] = Json::array(
      descriptions.map(d => Json::string(d)),
    )
  }
  Json::object(prop)
}

///|
/// 从 ACP `session/new` 返回的非模型 `configOptions`（如 `mode`、`thought_level`）或旧式 `modes`
/// 构建 AHP `SessionConfigSchema` 与默认值，供 `resolveSessionConfig` 和 `SessionState.config` 暴露给 VS Code。
fn AhpHost::sync_config_from_acp(
  self : AhpHost,
  sess_res : @acp.NewSessionResult,
) -> (Set[String], Bool) {
  let props : Map[String, Json] = Map([])
  let defaults : Map[String, Json] = Map([])
  let option_ids : Set[String] = Set([])
  let mut mode_uses_legacy = false

  for opt in sess_res.config_options {
    // 模型列表由 root/agentsChanged 走原生模型选择器，不重复暴露在 config 表单里
    if opt.category == Some("model") || opt.id == "model" {
      continue
    }
    if opt.options.length() == 0 {
      continue
    }
    let values : Array[String] = []
    let labels : Array[String] = []
    let descriptions : Array[String] = []
    let mut has_desc = false
    for choice in opt.options {
      values.push(choice.value)
      labels.push(choice.name)
      match choice.description {
        Some(d) if d.length() > 0 => {
          has_desc = true
          descriptions.push(d)
        }
        _ => descriptions.push("")
      }
    }
    let def_val : String? = if opt.current_value.length() > 0 {
      defaults[opt.id] = Json::string(opt.current_value)
      Some(opt.current_value)
    } else {
      None
    }
    props[opt.id] = build_enum_config_property(
      opt.name,
      def_val,
      values,
      labels,
      descriptions,
      has_desc,
    )
    option_ids.insert(opt.id)
  }

  // 回退兼容仅返回旧式 `modes.availableModes` 的 ACP Agent
  if !option_ids.contains("mode") && sess_res.modes.length() > 0 {
    mode_uses_legacy = true
    let values : Array[String] = []
    let labels : Array[String] = []
    let descriptions : Array[String] = []
    let mut has_desc = false
    for m in sess_res.modes {
      values.push(m.id)
      labels.push(m.name)
      match m.description {
        Some(d) if d.length() > 0 => {
          has_desc = true
          descriptions.push(d)
        }
        _ => descriptions.push("")
      }
    }
    if sess_res.current_mode_id is Some(cur) && cur.length() > 0 {
      defaults["mode"] = Json::string(cur)
    }
    props["mode"] = build_enum_config_property(
      "Mode",
      sess_res.current_mode_id,
      values,
      labels,
      descriptions,
      has_desc,
    )
    option_ids.insert("mode")
  }

  if props.length() > 0 {
    self.session_config_schema = Json::object({
      "type": Json::string("object"),
      "properties": Json::object(props),
    })
    self.session_config_defaults = defaults
  }
  (option_ids, mode_uses_legacy)
}

///|
/// 将客户端提交的会话配置变更转发到 ACP（仅转发 ACP 声明过的配置键，忽略 VS Code 内部键如 `sensitiveEditLocations`）。
async fn AhpHost::apply_acp_config_updates(
  self : AhpHost,
  acp_sess : AcpChatSession,
  cfg_obj : Map[String, Json],
  skip_defaults~ : Bool = false,
) -> Unit {
  for key, val_json in cfg_obj {
    if !acp_sess.config_option_ids.contains(key) {
      continue
    }
    guard val_json is String(val) && val.length() > 0 else { continue }
    if skip_defaults && self.session_config_defaults.get(key) == Some(val_json) {
      continue
    }
    if key == "mode" && acp_sess.mode_uses_legacy {
      acp_sess.client.set_mode(acp_sess.acp_session_id, val) catch {
        err => {
          if @async.is_being_cancelled() {
            raise err
          }
          self.log(
            "[acp] set_mode(\{val}) failed: \{format_bridge_error(err)}",
          )
        }
      }
    } else {
      let _ = acp_sess.client.set_config_option(
        acp_sess.acp_session_id,
        key,
        val,
      ) catch {
        err => {
          if @async.is_being_cancelled() {
            raise err
          }
          self.log(
            "[acp] set_config_option(\{key}=\{val}) failed: \{format_bridge_error(err)}",
          )
          []
        }
      }
    }
  }
}

///|
/// 确保共享常驻 `AcpClient` 已启动并完成 `initialize` 与（可选）`authenticate`。
/// 使用 `acp_start_lock` 串行化初始化，避免后台预热与首条 `createSession` 并发拉起两个子进程。
async fn AhpHost::ensure_shared_acp(
  self : AhpHost,
  group : @async.TaskGroup[Unit],
  command : String,
  args : Array[String],
  auth_method : String?,
) -> @acp.AcpClient {
  self.acp_start_lock.acquire()
  defer self.acp_start_lock.release()

  if self.shared_acp is Some(existing) {
    return existing
  }

  let started = now_ms()
  self.log("[acp] spawning shared process: \{command} \{args.join(" ")}")
  let client = @acp.AcpClient::spawn(
    group,
    command,
    args,
    on_stderr=line => self.log("[acp stderr] \{line.trim()}"),
  )
  // `errdefer`：握手或认证失败/取消时自动关闭子进程，成功返回后不触发
  errdefer client.close()

  self.shared_acp_gen += 1
  let my_gen = self.shared_acp_gen

  // 共享收消息循环：按 `sessionId` 将多会话的 update 与权限请求路由到对应 Chat
  group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    defer {
      if self.shared_acp_gen == my_gen {
        self.shared_acp = None
        for _, chat in self.chats {
          if chat.acp_session is Some(s) {
            s.close_permissions()
            chat.acp_session = None
          }
        }
        self.acp_session_to_chat.clear()
      }
    }
    client.run(
      on_update=async fn(note) { self.route_acp_update(note) },
      on_permission=async fn(req) { self.route_acp_permission(req) },
    )
  })

  let init_res = client.initialize()
  if init_res.auth_methods.length() > 0 {
    let chosen_auth = match auth_method {
      Some(m) => m
      None => init_res.auth_methods[0].id
    }
    self.log("[acp] authenticating shared process with '\{chosen_auth}'")
    client.authenticate(chosen_auth)
  }

  self.shared_acp = Some(client)
  let elapsed = now_ms() - started
  self.log("[acp] shared process warm and ready (\{elapsed}ms)")
  client
}

///|
/// 服务启动后后台预热共享 ACP 进程，并探测一次模型目录让 VS Code 连上就能看到真实模型。
async fn AhpHost::prewarm_acp(
  self : AhpHost,
  group : @async.TaskGroup[Unit],
  provider : String,
  command : String,
  args : Array[String],
  auth_method : String?,
) -> Unit {
  let client = self.ensure_shared_acp(group, command, args, auth_method) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      self.log(
        "[acp] prewarm failed (will retry on createSession): \{format_bridge_error(err)}",
      )
      return
    }
  }
  let cwd = match self.default_directory {
    Some(uri) => file_uri_to_path(uri)
    None => @env.current_dir().unwrap_or(".")
  }
  let probe = client.new_session(cwd) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      return
    }
  }
  let _ = self.sync_models_from_acp(provider, probe)
  let _ = self.sync_config_from_acp(probe)
  client.close_session(probe.session_id) catch {
    err => if @async.is_being_cancelled() { raise err }
  }
}

///|
/// 在已预热的共享 ACP 进程上快速创建新会话（仅一次 `session/new` RTT，省去冷启动）。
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
  let client = self.ensure_shared_acp(group, command, args, auth_method)
  let started = now_ms()
  let sess_res = client.new_session(cwd)
  let elapsed = now_ms() - started
  self.log("[acp] session ready: \{sess_res.session_id} (\{elapsed}ms)")

  let (model_config_id, current_model_id) = self.sync_models_from_acp(
    provider, sess_res,
  )
  let (config_option_ids, mode_uses_legacy) = self.sync_config_from_acp(
    sess_res,
  )
  let acp_sess = AcpChatSession::{
    client,
    acp_session_id: sess_res.session_id,
    markdown_part_id: None,
    reasoning_part_id: None,
    model_config_id,
    current_model_id,
    config_option_ids,
    mode_uses_legacy,
    tool_titles: {},
    tool_inputs: {},
    started_tools: Set([]),
    running_tools: Set([]),
    pending_permissions: {},
  }
  chat.acp_session = Some(acp_sess)
  self.acp_session_to_chat[sess_res.session_id] = chat.resource
  acp_sess
}

///|
async fn AhpHost::route_acp_update(
  self : AhpHost,
  note : @acp.SessionNotification,
) -> Unit {
  guard self.acp_session_to_chat.get(note.session_id) is Some(chat_uri) else {
    return
  }
  guard self.chats.get(chat_uri) is Some(chat) else { return }
  guard chat.acp_session is Some(acp_sess) else { return }
  self.handle_acp_update(chat_uri, chat, acp_sess, note)
}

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
/// 确保工具调用已通过 `chat/toolCallStart` 注册（幂等）。
async fn AhpHost::ensure_tool_started(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  turn_id : String,
  tool_call_id : String,
  tool_name : String,
  title : String,
) -> Unit {
  if acp_sess.started_tools.contains(tool_call_id) {
    return
  }
  acp_sess.started_tools.insert(tool_call_id)
  self.apply_and_broadcast_action(
    chat_uri,
    @ahp.action_chat_tool_call_start(turn_id, tool_call_id, tool_name, title),
  )
}

///|
/// 将单条 ACP `session/update` 通过纯 Reducer 同步更新内存状态树并实时广播到 AHP。
async fn AhpHost::handle_acp_update(
  self : AhpHost,
  chat_uri : String,
  chat : ChatRecord,
  acp_sess : AcpChatSession,
  note : @acp.SessionNotification,
) -> Unit {
  // 标题与模式更新不依赖 activeTurn
  if note.update is @acp.SessionUpdate::SessionInfoUpdate(Some(title)) {
    chat.state.title = title
    if self.sessions.get(chat.session_resource) is Some(session) {
      session.modified_at = now_iso()
      self.apply_and_broadcast_action(
        session.resource,
        @ahp.action_session_title_changed(title),
      )
    }
    self.sync_chat_summary(chat)
    return
  }
  if note.update is @acp.SessionUpdate::CurrentModeUpdate(mode_id) {
    if self.sessions.get(chat.session_resource) is Some(session) {
      self.apply_and_broadcast_action(
        session.resource,
        Json::object({
          "type": Json::string("session/configChanged"),
          "config": Json::object({ "mode": Json::string(mode_id) }),
        }),
      )
    }
    return
  }

  guard chat.state.active_turn is Some(active) else { return }
  let turn_id = active.id

  match note.update {
    AgentMessageChunk(text) => {
      acp_sess.reasoning_part_id = None
      let part_id = match acp_sess.markdown_part_id {
        Some(existing) => existing
        None => {
          let created_id = "part-\{self.next_part_seq}"
          self.next_part_seq += 1
          acp_sess.markdown_part_id = Some(created_id)
          self.apply_and_broadcast_action(
            chat_uri,
            @ahp.action_chat_response_part(
              turn_id,
              @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{
                id: created_id,
                content: "",
              }),
            ),
          )
          created_id
        }
      }
      self.apply_and_broadcast_action(
        chat_uri,
        @ahp.action_chat_delta(turn_id, part_id, text),
      )
    }
    AgentThoughtChunk(text) => {
      acp_sess.markdown_part_id = None
      let part_id = match acp_sess.reasoning_part_id {
        Some(existing) => existing
        None => {
          let created_id = "thought-\{self.next_part_seq}"
          self.next_part_seq += 1
          acp_sess.reasoning_part_id = Some(created_id)
          self.apply_and_broadcast_action(
            chat_uri,
            @ahp.action_chat_response_part(
              turn_id,
              @ahp.ResponsePart::Reasoning(@ahp.ReasoningPart::{
                id: created_id,
                content: "",
              }),
            ),
          )
          created_id
        }
      }
      self.apply_and_broadcast_action(
        chat_uri,
        @ahp.action_chat_reasoning(turn_id, part_id, text),
      )
    }
    ToolCall(ev) => {
      acp_sess.markdown_part_id = None
      acp_sess.reasoning_part_id = None
      let title = ev.title.unwrap_or(ev.tool_call_id)
      acp_sess.tool_titles[ev.tool_call_id] = title
      if format_tool_json(ev.raw_input) is Some(inp) {
        acp_sess.tool_inputs[ev.tool_call_id] = inp
      }
      self.ensure_tool_started(
        chat_uri,
        acp_sess,
        turn_id,
        ev.tool_call_id,
        ev.tool_name.unwrap_or(ev.tool_call_id),
        title,
      )
      // 注意：status == "pending" 时可能紧随 session/request_permission，绝不抢发 confirmed="not-needed"
      let is_executing_or_done = ev.status == Some("in_progress") ||
        ev.status == Some("completed") ||
        ev.status == Some("failed")
      if is_executing_or_done && !acp_sess.running_tools.contains(ev.tool_call_id) {
        acp_sess.running_tools.insert(ev.tool_call_id)
        self.apply_and_broadcast_action(
          chat_uri,
          @ahp.action_chat_tool_call_ready(
            turn_id,
            ev.tool_call_id,
            title,
            tool_input?=acp_sess.tool_inputs.get(ev.tool_call_id),
            confirmed="not-needed",
          ),
        )
      }
      if ev.status == Some("completed") || ev.status == Some("failed") {
        acp_sess.running_tools.remove(ev.tool_call_id)
        let ok = ev.status == Some("completed")
        self.apply_and_broadcast_action(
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
      if format_tool_json(ev.raw_input) is Some(inp) {
        acp_sess.tool_inputs[ev.tool_call_id] = inp
      }
      let title = acp_sess.tool_titles
        .get(ev.tool_call_id)
        .unwrap_or(ev.tool_call_id)
      self.ensure_tool_started(
        chat_uri,
        acp_sess,
        turn_id,
        ev.tool_call_id,
        ev.tool_name.unwrap_or(ev.tool_call_id),
        title,
      )
      // 仅对尚未进入 running 态的工具发 toolCallReady，避免用户审批通过后再重复发一次
      if ev.status == Some("in_progress") &&
        !acp_sess.running_tools.contains(ev.tool_call_id) {
        acp_sess.running_tools.insert(ev.tool_call_id)
        self.apply_and_broadcast_action(
          chat_uri,
          @ahp.action_chat_tool_call_ready(
            turn_id,
            ev.tool_call_id,
            title,
            tool_input?=acp_sess.tool_inputs.get(ev.tool_call_id),
            confirmed="not-needed",
          ),
        )
      } else if ev.status == Some("completed") || ev.status == Some("failed") {
        acp_sess.running_tools.remove(ev.tool_call_id)
        let ok = ev.status == Some("completed")
        self.apply_and_broadcast_action(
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
      self.apply_and_broadcast_action(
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
  // 通过纯 Reducer 进入 pending-confirmation，自动将 chat.state.status 更新为 InputNeeded (24)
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
  if approved {
    // 标记已进入 running 态，避免 ACP 随后推 in_progress 时重复发 toolCallReady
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

///|
/// 通过真实 ACP v1 会话执行一轮对话，并将流式结果、取消或错误通过纯 Reducer 映射回 AHP。
async fn AhpHost::run_acp_prompt(
  self : AhpHost,
  chat_uri : String,
  acp_sess : AcpChatSession,
  turn_id : String,
  user_text : String,
  requested_model : String?,
  started_ms : Int64,
) -> Unit {
  acp_sess.markdown_part_id = None
  acp_sess.reasoning_part_id = None

  // 仅当用户显式选择了与当前不同的模型时才发切换请求，避免首轮多一次多余 RTT
  if requested_model is Some(model_id) &&
    model_id != "default" &&
    Some(model_id) != acp_sess.current_model_id {
    match acp_sess.model_config_id {
      Some(cfg_id) => {
        let switched : Bool = try {
          let _ = acp_sess.client.set_config_option(
            acp_sess.acp_session_id,
            cfg_id,
            model_id,
          )
          true
        } catch {
          err => {
            if @async.is_being_cancelled() {
              raise err
            }
            self.log(
              "[acp] set_config_option(model=\{model_id}) failed: \{format_bridge_error(err)}",
            )
            false
          }
        }
        if switched {
          acp_sess.current_model_id = Some(model_id)
        }
      }
      None => {
        let switched : Bool = try {
          acp_sess.client.set_model(acp_sess.acp_session_id, model_id)
          true
        } catch {
          err => {
            if @async.is_being_cancelled() {
              raise err
            }
            self.log(
              "[acp] set_model(\{model_id}) failed: \{format_bridge_error(err)}",
            )
            false
          }
        }
        if switched {
          acp_sess.current_model_id = Some(model_id)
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

  acp_sess.markdown_part_id = None
  acp_sess.reasoning_part_id = None

  if !self.is_turn_active(chat_uri, turn_id) {
    return
  }
  let elapsed = now_ms() - started_ms
  let duration = if elapsed < 0L { 0L } else { elapsed }
  guard self.chats.get(chat_uri) is Some(chat) else { return }
  chat.state.modified_at = now_iso()

  match prompt_result {
    Ok(stop_reason) =>
      if stop_reason == "cancelled" {
        self.apply_and_broadcast_action(
          chat_uri,
          @ahp.action_chat_turn_cancelled(turn_id, duration),
        )
        self.sync_chat_summary(chat)
      } else {
        self.apply_and_broadcast_action(
          chat_uri,
          @ahp.action_chat_turn_complete(turn_id, duration),
        )
        self.sync_chat_summary(chat)
      }
    Err(err) => {
      let msg = format_bridge_error(err)
      self.apply_and_broadcast_action(
        chat_uri,
        @ahp.action_chat_error(turn_id, duration, "acp_error", msg),
      )
      self.sync_chat_summary(chat)
    }
  }
}
