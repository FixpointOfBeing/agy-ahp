///|
/// ACP 常驻子进程与会话生命周期管理（预热、复用、按需创建与优雅销毁）。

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
/// 共享 ACP 收消息循环意外退出时，清理当前代次绑定的内存会话引用，使后续请求自动重拉新进程。
fn AhpHost::reset_shared_acp_on_exit(self : AhpHost, exited_gen : Int) -> Unit {
  if self.shared_acp_gen != exited_gen {
    return
  }
  self.shared_acp = None
  for _, chat in self.chats {
    if chat.acp_session is Some(s) {
      s.close_permissions()
      chat.acp_session = None
    }
  }
  self.acp_session_to_chat.clear()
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
  // `errdefer`：仅当握手/认证抛错或被取消时自动关闭子进程，正常返回后不触发
  errdefer client.close()

  self.shared_acp_gen += 1
  let my_gen = self.shared_acp_gen

  group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    defer self.reset_shared_acp_on_exit(my_gen)
    client.run(
      on_update=async fn(note) { self.route_acp_update(note) },
      on_permission=async fn(req) { self.route_acp_permission(req) },
    )
  })

  let init_res = client.initialize()
  if init_res.auth_methods.length() > 0 {
    let chosen_auth = auth_method.unwrap_or(init_res.auth_methods[0].id)
    self.log("[acp] authenticating shared process with '\{chosen_auth}'")
    client.authenticate(chosen_auth)
  }

  self.shared_acp = Some(client)
  let elapsed = now_ms() - started
  self.log("[acp] shared process warm and ready (\{elapsed}ms)")
  client
}

///|
/// 服务启动后后台预热共享 ACP 进程，并探测一次模型与配置项让 VS Code 连上就能立即看到真实选项。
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
