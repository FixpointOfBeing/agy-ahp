///|
/// ACP v1 → `@ahp_host.AhpHost` 桥接器：管理共享常驻 ACP 进程（默认 `agy acp`）与多会话生命周期。
///
/// 底层 AHP 协议握手、快照 Reducer、多客户端广播、分片编号与工具审批挂起队列均复用 `@ahp_host` SDK，
/// 本包仅负责将 ACP 子进程的 stdio 会话与 `@ahp_host.AgentHooks` / `@ahp_host.TurnContext` 对接。

///|
/// 严格启动模式（`strict_startup=true`）下，ACP 子进程启动、认证或模型探测失败时抛出的错误。
#derive(Eq, Debug)
pub(all) suberror AcpStartupError {
  AcpStartupError(String)
}

///|
priv struct AcpChatSession {
  client : @acp.AcpClient
  acp_session_id : String
  mut model_config_id : String?
  mut current_model_id : String?
  config_option_ids : Set[String]
  mode_uses_legacy : Bool
  tool_titles : Map[String, String]
  tool_inputs : Map[String, String]
  mut context_used : Int64?
  mut context_size : Int64?
  mut total_input_tokens : Int64
  mut total_output_tokens : Int64
  mut usage_updates : Int
}

///|
priv struct AcpBridge {
  provider : String
  command : String
  args : Array[String]
  auth_method : String?
  connect_acp : ((@async.TaskGroup[Unit]) -> @acp.AcpClient)?
  strict_startup : Bool
  startup_timeout_ms : Int
  on_startup_stage : ((String) -> Unit)?
  start_lock : @async.Mutex
  mut shared_acp : @acp.AcpClient?
  mut shared_acp_gen : Int
  mut host_ref : @ahp_host.AhpHost?
  mut known_models : Array[@ahp.SessionModelInfo]
  sessions_by_chat : Map[String, AcpChatSession]
  chat_by_acp_id : Map[String, String]
}

///|
fn format_bridge_error(err : Error) -> String {
  match err {
    AcpStartupError(msg) => msg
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
fn AcpBridge::log(self : AcpBridge, msg : String) -> Unit {
  if self.host_ref is Some(host) {
    host.log(msg)
  }
}

///|
fn AcpBridge::report_stage(self : AcpBridge, stage : String) -> Unit {
  if self.on_startup_stage is Some(cb) {
    cb(stage)
  }
}

///|
fn AcpBridge::reset_on_process_exit(self : AcpBridge, exited_gen : Int) -> Unit {
  if self.shared_acp_gen != exited_gen {
    return
  }
  self.shared_acp = None
  self.sessions_by_chat.clear()
  self.chat_by_acp_id.clear()
}

///|
fn AcpBridge::close_all(self : AcpBridge) -> Unit {
  self.sessions_by_chat.clear()
  self.chat_by_acp_id.clear()
  if self.shared_acp is Some(client) {
    client.close()
    self.shared_acp = None
  }
}

///|
async fn AcpBridge::dispose_chat(self : AcpBridge, chat_uri : String) -> Unit {
  guard self.sessions_by_chat.get(chat_uri) is Some(acp_sess) else { return }
  self.sessions_by_chat.remove(chat_uri)
  self.chat_by_acp_id.remove(acp_sess.acp_session_id)
  acp_sess.client.close_session(acp_sess.acp_session_id) catch {
    err => if @async.is_being_cancelled() { raise err }
  }
}

///|
/// 确保共享常驻 `AcpClient` 已启动并完成 `initialize` 与（可选）`authenticate`。
async fn AcpBridge::ensure_shared_acp(
  self : AcpBridge,
  group : @async.TaskGroup[Unit],
) -> @acp.AcpClient {
  self.start_lock.acquire()
  defer self.start_lock.release()

  if self.shared_acp is Some(existing) {
    return existing
  }

  let started = @env.now().reinterpret_as_int64()
  self.report_stage("Starting \{self.command} \{self.args.join(" ")}...")
  self.log("[acp] spawning shared process: \{self.command} \{self.args.join(" ")}")
  let client = match self.connect_acp {
    Some(connect) => connect(group)
    None =>
      @acp.AcpClient::spawn(
        group,
        self.command,
        self.args,
        on_stderr=line => self.log("[acp stderr] \{line.trim()}"),
      )
  }
  // 失败时仅终止子进程并关闭 stdin，让 `group` 内的 stdout/stderr 读循环自然收到 EOF 退出，
  // 避免在 `with_task_group` 内提前关闭读管道导致 Windows IOCP 死锁。
  errdefer client.terminate_process()

  self.shared_acp_gen += 1
  let my_gen = self.shared_acp_gen

  group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    defer self.reset_on_process_exit(my_gen)
    client.run(
      on_update=async fn(note) { self.route_acp_update(note) },
      on_permission=async fn(req) { self.route_acp_permission(req) },
    )
  })

  let init_res = client.initialize()
  if init_res.auth_methods.length() > 0 {
    let chosen_auth = self.auth_method.unwrap_or(init_res.auth_methods[0].id)
    self.report_stage("Authenticating \{self.command} (\{chosen_auth})...")
    self.log("[acp] authenticating shared process with '\{chosen_auth}'")
    client.authenticate(chosen_auth)
  }

  self.shared_acp = Some(client)
  let elapsed = @env.now().reinterpret_as_int64() - started
  self.log("[acp] shared process warm and ready (\{elapsed}ms)")
  client
}

///|
/// 启动共享 ACP 进程并完成认证与模型/配置探测。
/// - `strict_startup=true`：加超时保护并将任何启动/认证失败向上抛出（供 CLI 启动门控快速退出）；
/// - `strict_startup=false`：后台静默预热，失败仅记录日志，留待后续 `createSession` 重试。
async fn AcpBridge::prewarm(
  self : AcpBridge,
  group : @async.TaskGroup[Unit],
  host : @ahp_host.AhpHost,
) -> Unit {
  let run_prewarm = async fn() {
    let client = self.ensure_shared_acp(group)
    let cwd = match host.default_directory() {
      Some(uri) => @ahp_host.file_uri_to_path(uri)
      None => @env.current_dir().unwrap_or(".")
    }
    self.report_stage("Loading models and session config...")
    let probe = client.new_session(cwd)
    let _ = self.sync_models(host, probe)
    let _ = self.sync_config(host, probe)
    client.close_session(probe.session_id) catch {
      err => if @async.is_being_cancelled() { raise err }
    }
  }

  if self.strict_startup {
    let timeout_secs = self.startup_timeout_ms / 1000
    let timeout_err = AcpStartupError(
      "timed out after \{timeout_secs}s waiting for \{self.command} authentication",
    )
    @async.with_timeout(self.startup_timeout_ms, error=timeout_err, run_prewarm) catch {
      err => {
        if @async.is_being_cancelled() {
          raise err
        }
        raise AcpStartupError(format_bridge_error(err))
      }
    }
  } else {
    run_prewarm() catch {
      err => {
        if @async.is_being_cancelled() {
          raise err
        }
        self.log(
          "[acp] prewarm failed (will retry on createSession): \{format_bridge_error(err)}",
        )
      }
    }
  }
}

///|
/// 在已预热的共享 ACP 进程上快速创建会话并绑定到 `chat_uri`。
async fn AcpBridge::start_session_for_chat(
  self : AcpBridge,
  group : @async.TaskGroup[Unit],
  host : @ahp_host.AhpHost,
  chat_uri : String,
  working_directories : Array[String]?,
  client_config : Map[String, Json],
) -> Unit {
  let cwd = match working_directories {
    Some(dirs) if dirs.length() > 0 => @ahp_host.file_uri_to_path(dirs[0])
    _ => @env.current_dir().unwrap_or(".")
  }
  let acp_sess = try {
    let client = self.ensure_shared_acp(group)
    let started = @env.now().reinterpret_as_int64()
    let sess_res = client.new_session(cwd)
    let elapsed = @env.now().reinterpret_as_int64() - started
    self.log("[acp] session ready: \{sess_res.session_id} (\{elapsed}ms)")

    let (model_config_id, current_model_id) = self.sync_models(host, sess_res)
    let (config_option_ids, mode_uses_legacy) = self.sync_config(host, sess_res)
    AcpChatSession::{
      client,
      acp_session_id: sess_res.session_id,
      model_config_id,
      current_model_id,
      config_option_ids,
      mode_uses_legacy,
      tool_titles: {},
      tool_inputs: {},
      context_used: None,
      context_size: None,
      total_input_tokens: 0L,
      total_output_tokens: 0L,
      usage_updates: 0,
    }
  } catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      @rpc.rpc_error(
        @rpc.internal_error,
        "failed to start ACP agent: \{format_bridge_error(err)}",
      )
    }
  }

  self.sessions_by_chat[chat_uri] = acp_sess
  self.chat_by_acp_id[acp_sess.acp_session_id] = chat_uri
  if client_config.length() > 0 {
    self.apply_config_updates(host, acp_sess, client_config, skip_defaults=true)
  }
}

///|
/// 创建一个对接外部 ACP v1 子进程（默认 `agy acp`）的 `@ahp_host.AhpHost`。
pub fn new_acp_host(
  command~ : String = "agy",
  args~ : Array[String] = ["acp"],
  provider~ : String = "antigravity",
  display_name~ : String = "Antigravity",
  description~ : String = "Google Antigravity via ACP v1",
  auth_method? : String,
  connect_acp? : (@async.TaskGroup[Unit]) -> @acp.AcpClient,
  default_directory? : String,
  allowed_roots? : Array[String],
  server_version~ : String = "0.1.0",
  strict_startup~ : Bool = false,
  startup_timeout_ms~ : Int = 60_000,
  on_startup_stage? : (String) -> Unit,
  on_log? : (String) -> Unit,
) -> @ahp_host.AhpHost {
  let bridge = AcpBridge::{
    provider,
    command,
    args,
    auth_method,
    connect_acp,
    strict_startup,
    startup_timeout_ms,
    on_startup_stage,
    start_lock: @async.Mutex::Mutex(),
    shared_acp: None,
    shared_acp_gen: 0,
    host_ref: None,
    known_models: [],
    sessions_by_chat: {},
    chat_by_acp_id: {},
  }
  let initial_agent = @ahp.AgentInfo::{
    provider,
    display_name,
    description,
    models: [
      @ahp.SessionModelInfo::{
        id: "default",
        provider,
        name: "Agent Default",
        max_context_window: None,
      },
    ],
  }
  let hooks = @ahp_host.AgentHooks::{
    on_turn: async fn(ctx, req) { bridge.run_turn(ctx, req) },
    on_background_start: Some(async fn(group, host) {
      bridge.prewarm(group, host)
    }),
    on_background_stop: Some(fn() { bridge.close_all() }),
    on_session_created: Some(
      async fn(group, host, _sess_uri, chat_uri, dirs, cfg) {
        bridge.start_session_for_chat(group, host, chat_uri, dirs, cfg)
      },
    ),
    on_session_config_changed: Some(async fn(_sess_uri, chat_uri, cfg_obj) {
      if bridge.host_ref is Some(host) &&
        bridge.sessions_by_chat.get(chat_uri) is Some(acp_sess) {
        bridge.apply_config_updates(host, acp_sess, cfg_obj)
      }
    }),
    on_turn_cancelled: Some(async fn(chat_uri, _turn_id) {
      if bridge.sessions_by_chat.get(chat_uri) is Some(acp_sess) {
        acp_sess.client.cancel(acp_sess.acp_session_id) catch {
          err => if @async.is_being_cancelled() { raise err }
        }
      }
    }),
    on_chat_disposed: Some(async fn(chat_uri) { bridge.dispose_chat(chat_uri) }),
  }
  let host = @ahp_host.AhpHost::new(
    initial_agent,
    hooks,
    default_directory?,
    allowed_roots?,
    server_version~,
    on_log?,
  )
  bridge.host_ref = Some(host)
  host
}
