///|
/// 通用 ACP v1 客户端：通过 `@rpc.Endpoint`（stdio NDJSON 或内存通道）与任意 ACP v1 Agent 通信。
struct AcpClient {
  endpoint : @rpc.Endpoint
  process : @process.Process?
  stdin_writer : @process.WriteToProcess?
  stdout_reader : @process.ReadFromProcess?
  stderr_reader : @process.ReadFromProcess?
}

///|
/// 基于任意已建立的 `@rpc.Endpoint` 创建 `AcpClient`（便于单元测试用内存通道驱动）。
pub fn AcpClient::from_endpoint(endpoint : @rpc.Endpoint) -> AcpClient {
  AcpClient::{
    endpoint,
    process: None,
    stdin_writer: None,
    stdout_reader: None,
    stderr_reader: None,
  }
}

///|
/// 启动外部 ACP v1 子进程（例如 `agy acp`）并建立 stdio NDJSON `AcpClient`。
/// 子进程与 stderr 排空协程都挂在 `group` 下，随任务组退出自动清理。
pub async fn AcpClient::spawn(
  group : @async.TaskGroup[Unit],
  command : String,
  args : Array[String],
  cwd? : StringView,
  on_stderr? : (String) -> Unit,
) -> AcpClient {
  let (child_stdin, stdin_writer) = @process.write_to_process()
  let (stdout_reader, child_stdout) = @process.read_from_process()
  let (stderr_reader, child_stderr) = @process.read_from_process()

  let proc = @process.spawn(
    group,
    command,
    args,
    stdin=child_stdin,
    stdout=child_stdout,
    stderr=child_stderr,
    cwd?,
    cancel_handler=@process.graceful_cancel(timeout=2000),
    no_wait=true,
  )

  // 持续排空子进程 stderr，防止 stderr 管道满导致子进程阻塞
  group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    while stderr_reader.read_until("\n") is Some(line) {
      if on_stderr is Some(cb) {
        cb(line)
      }
    }
  })

  // ACP prompt 可能持续数分钟，默认不设置全局短超时，需要时在单次 call 传 timeout_ms
  let endpoint = @rpc.Endpoint::from_lines(
    stdout_reader,
    stdin_writer,
    limit=16 * 1024 * 1024,
    timeout_ms=None,
  )
  AcpClient::{
    endpoint,
    process: Some(proc),
    stdin_writer: Some(stdin_writer),
    stdout_reader: Some(stdout_reader),
    stderr_reader: Some(stderr_reader),
  }
}

///|
/// 温和终止子进程（关闭 `stdin` 并取消子进程句柄），不强行关闭仍在被异步读循环持有的 `stdout`/`stderr` 管道，
/// 避免在 `with_task_group` 尚未取消读任务前关闭管道触发 Windows IOCP 死锁。
pub fn AcpClient::terminate_process(self : AcpClient) -> Unit {
  if self.stdin_writer is Some(w) {
    w.close()
  }
  if self.process is Some(proc) {
    proc.cancel()
  }
}

///|
/// 关闭底层管道并终止子进程（幂等；须在 `with_task_group` 外层调用以确保读循环已退出）。
pub fn AcpClient::close(self : AcpClient) -> Unit {
  self.terminate_process()
  if self.stdout_reader is Some(r) {
    r.close()
  }
  if self.stderr_reader is Some(r) {
    r.close()
  }
}

///|
/// 驱动底层 JSON-RPC 收消息循环，将 `session/update` 与 `session/request_permission` 回调给上层。
pub async fn AcpClient::run(
  self : AcpClient,
  on_update? : async (SessionNotification) -> Unit,
  on_permission? : async (PermissionRequest) -> PermissionOutcome,
) -> Unit {
  self.endpoint.run(
    on_request=async fn(meth, params) {
      match meth {
        "session/request_permission" => {
          let req = parse_permission_request(params) catch {
            ProtocolError(msg) => @rpc.invalid_params_error(msg)
          }
          let outcome = match on_permission {
            Some(cb) => cb(req)
            None => PermissionOutcome::Cancelled
          }
          outcome.to_json()
        }
        _ => @rpc.method_not_found_error(meth)
      }
    },
    on_notify=async fn(meth, params) {
      match meth {
        "session/update" =>
          if on_update is Some(cb) &&
            parse_session_notification(params) is Some(note) {
            cb(note)
          }
        _ => ()
      }
    },
  )
}

///|
/// 发送 ACP `initialize` 握手请求（`protocolVersion: 1`）。
pub async fn AcpClient::initialize(
  self : AcpClient,
  client_name~ : String = "agy-ahp",
  client_version~ : String = "0.1.0",
  timeout_ms~ : Int = 30000,
) -> InitializeResult {
  let params = Json::object({
    "protocolVersion": Json::number(1.0),
    "clientCapabilities": Json::object({}),
    "clientInfo": Json::object({
      "name": Json::string(client_name),
      "version": Json::string(client_version),
    }),
  })
  let res = self.endpoint.call("initialize", params~, timeout_ms~)
  parse_initialize_result(res)
}

///|
/// 发送 ACP `authenticate` 请求（例如 `agy acp` 需要的 `"oauth-personal"`）。
pub async fn AcpClient::authenticate(
  self : AcpClient,
  method_id : String,
  timeout_ms~ : Int = 30000,
) -> Unit {
  let params = Json::object({ "methodId": Json::string(method_id) })
  let _ = self.endpoint.call("authenticate", params~, timeout_ms~)
}

///|
/// 发送 ACP `session/new` 创建新会话。
pub async fn AcpClient::new_session(
  self : AcpClient,
  cwd : String,
  timeout_ms~ : Int = 30000,
) -> NewSessionResult {
  let params = Json::object({
    "cwd": Json::string(cwd),
    "mcpServers": Json::array([]),
  })
  let res = self.endpoint.call("session/new", params~, timeout_ms~)
  parse_new_session_result(res)
}

///|
/// 发送 ACP `session/close` 关闭会话。
pub async fn AcpClient::close_session(
  self : AcpClient,
  session_id : String,
  timeout_ms~ : Int = 10000,
) -> Unit {
  let params = Json::object({ "sessionId": Json::string(session_id) })
  let _ = self.endpoint.call("session/close", params~, timeout_ms~)
}

///|
/// 发送 ACP `session/prompt` 发起一轮对话，返回最终 `stopReason`（如 `"end_turn"` / `"cancelled"`）。
pub async fn AcpClient::prompt(
  self : AcpClient,
  session_id : String,
  text : String,
) -> String {
  let params = Json::object({
    "sessionId": Json::string(session_id),
    "prompt": Json::array([
      Json::object({
        "type": Json::string("text"),
        "text": Json::string(text),
      }),
    ]),
  })
  let res = self.endpoint.call("session/prompt", params~)
  match res {
    Object(obj) => get_string(obj, "stopReason").unwrap_or("end_turn")
    _ => "end_turn"
  }
}

///|
/// 发送 ACP `session/cancel` 通知，请求中止当前进行中的 Turn。
pub async fn AcpClient::cancel(self : AcpClient, session_id : String) -> Unit {
  let params = Json::object({ "sessionId": Json::string(session_id) })
  self.endpoint.notify("session/cancel", params~)
}

///|
/// 发送 ACP `session/set_config_option` 更新配置项（如模型/思考深度/模式），返回最新配置列表。
pub async fn AcpClient::set_config_option(
  self : AcpClient,
  session_id : String,
  config_id : String,
  value : String,
  timeout_ms~ : Int = 15000,
) -> Array[ConfigOption] {
  let params = Json::object({
    "sessionId": Json::string(session_id),
    "configId": Json::string(config_id),
    "value": Json::string(value),
  })
  let res = self.endpoint.call("session/set_config_option", params~, timeout_ms~)
  match res {
    Object(obj) => parse_config_options(obj.get("configOptions"))
    _ => []
  }
}

///|
/// 发送旧式 ACP `session/set_model` 切换模型。
pub async fn AcpClient::set_model(
  self : AcpClient,
  session_id : String,
  model_id : String,
  timeout_ms~ : Int = 15000,
) -> Unit {
  let params = Json::object({
    "sessionId": Json::string(session_id),
    "modelId": Json::string(model_id),
  })
  let _ = self.endpoint.call("session/set_model", params~, timeout_ms~)
}

///|
/// 发送旧式 ACP `session/set_mode` 切换运行模式。
pub async fn AcpClient::set_mode(
  self : AcpClient,
  session_id : String,
  mode_id : String,
  timeout_ms~ : Int = 15000,
) -> Unit {
  let params = Json::object({
    "sessionId": Json::string(session_id),
    "modeId": Json::string(mode_id),
  })
  let _ = self.endpoint.call("session/set_mode", params~, timeout_ms~)
}
