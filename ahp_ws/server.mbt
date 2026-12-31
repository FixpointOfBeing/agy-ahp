///|
/// 服务端侧 HTTP `/healthz` 与 WebSocket `/ahp` 传输宿主（默认端口 `18765`）。

///|
pub let default_port : Int = 18765

///|
pub let default_ws_path : String = "/ahp"

///|
/// VS Code Agents Window（Electron 渲染进程直连 WebSocket）默认携带的 Origin。
pub let default_vscode_origin : String = "vscode-file://vscode-app"

///|
/// AHP HTTP/WebSocket 监听配置。
/// - `auth_token`：WebSocket 访问令牌（强制校验；若为空串，`AhpServer::bind` 会自动生成安全随机令牌）。
/// - `allowed_origins`：允许发起 WebSocket 握手的 `Origin` 白名单；默认仅放行 VS Code 桌面端 `vscode-file://vscode-app` 以及不带 `Origin` 的原生/CLI 客户端，拒绝任意浏览器网页 CSWSH。
/// - `wire_tap`：是否将原始 JSON-RPC 收发帧打印到 `on_log`（默认关闭，防止敏感 prompt/工具输出写入终端日志）。
pub(all) struct ServerConfig {
  host : String
  port : Int
  ws_path : String
  auth_token : String
  allowed_origins : Array[String]
  wire_tap : Bool
  on_log : ((String) -> Unit)?
}

///|
/// 返回默认监听配置（`127.0.0.1:18765`，路径 `/ahp`，自动生成随机访问令牌，默认允许 `vscode-file://vscode-app`、拒绝未列白名单的浏览器 Origin，默认关闭 wire-tap）。
pub fn ServerConfig::default(
  auth_token? : String,
  on_log? : (String) -> Unit,
) -> ServerConfig {
  let resolved_token = match auth_token {
    Some(tok) if tok.length() > 0 => tok
    _ => generate_auth_token()
  }
  ServerConfig::{
    host: "127.0.0.1",
    port: default_port,
    ws_path: default_ws_path,
    auth_token: resolved_token,
    allowed_origins: [default_vscode_origin],
    wire_tap: false,
    on_log,
  }
}

///|
fn split_path_and_query(raw_path : String) -> (String, String?) {
  match raw_path.find("?") {
    None => (raw_path, None)
    Some(idx) => {
      let path = raw_path[:idx].to_owned()
      let query = raw_path[idx + 1:].to_owned()
      (path, Some(query))
    }
  }
}

///|
fn extract_query_param(query : String, key : String) -> String? {
  for pair in query.split("&") {
    if pair.find("=") is Some(eq_idx) && pair[:eq_idx].to_owned() == key {
      return Some(pair[eq_idx + 1:].to_owned())
    }
  }
  None
}

///|
///|
/// 常量时间字节串比较（避免基于逐字符短路返回产生时序侧信道）。
fn constant_time_eq(a : String, b : String) -> Bool {
  let ba = @utf8.encode(a)
  let bb = @utf8.encode(b)
  let len_a = ba.length()
  let len_b = bb.length()
  let max_len = if len_a > len_b { len_a } else { len_b }
  let mut diff : Int = len_a ^ len_b
  for i = 0; i < max_len; i = i + 1 {
    let x = if i < len_a { ba[i].to_int() } else { 0 }
    let y = if i < len_b { bb[i].to_int() } else { 0 }
    diff = diff | (x ^ y)
  }
  diff == 0
}

///|
/// 校验浏览器 `Origin` 头以防御跨站 WebSocket 劫持（CSWSH）：
/// - 未携带 `Origin`（如 CLI 与原生 SDK 客户端）默认放行；
/// - 携带 `Origin`（如 VS Code Agents Window 的 `vscode-file://vscode-app` 或浏览器网页）仅当精确命中 `allowed_origins` 时放行。
fn is_origin_allowed(
  req : @http.Request,
  allowed_origins : Array[String],
) -> Bool {
  let origin_key = @http.CaseInsensitiveString("origin")
  match req.headers.get(origin_key) {
    None => true
    Some(origin) => allowed_origins.contains(origin)
  }
}

///|
fn is_authorized(
  req : @http.Request,
  query : String?,
  expected_token : String,
) -> Bool {
  if expected_token.length() == 0 {
    return false
  }
  let header_key = @http.CaseInsensitiveString("authorization")
  let provided : String? = match req.headers.get(header_key) {
    Some(val) if val.has_prefix("Bearer ") => Some(val[7:].to_owned())
    _ =>
      match query {
        // 同时接受通用 `?token=` 与 VS Code `connectionToken` 使用的 `?tkn=`
        Some(q) =>
          match extract_query_param(q, "token") {
            Some(tok) => Some(tok)
            None => extract_query_param(q, "tkn")
          }
        None => None
      }
  }
  match provided {
    Some(actual) => constant_time_eq(actual, expected_token)
    None => false
  }
}

///|
/// 承载 `/healthz` 与 `/ahp` WebSocket 升级的服务实例。
struct AhpServer {
  http_server : @http.Server
  config : ServerConfig
  host : @ahp_host.AhpHost
  mut next_conn_id : Int
}

///|
/// 绑定本地端口并创建 `AhpServer`（端口传 `0` 可由操作系统自动分配空闲端口）。
/// 若 `config.auth_token` 为空串，自动生成密码学安全的随机令牌，不允许无令牌访问。
pub async fn AhpServer::bind(
  config : ServerConfig,
  host : @ahp_host.AhpHost,
) -> AhpServer {
  let effective_config = if config.auth_token.length() == 0 {
    ServerConfig::{ ..config, auth_token: generate_auth_token() }
  } else {
    config
  }
  let addr = @socket.Addr::parse(
    "\{effective_config.host}:\{effective_config.port}",
  )
  let http_server = @http.Server::Server(addr, reuse_addr=true)
  AhpServer::{ http_server, config: effective_config, host, next_conn_id: 1 }
}

///|
pub fn AhpServer::port(self : AhpServer) -> Int {
  self.http_server.addr.port()
}

///|
/// 返回当前服务生效的访问令牌。
pub fn AhpServer::auth_token(self : AhpServer) -> String {
  self.config.auth_token
}

///|
/// 返回已拼接 `?token=<token>` 的完整 WebSocket 连接 URL。
pub fn AhpServer::ws_url(self : AhpServer) -> String {
  append_token_to_url(
    "ws://\{self.config.host}:\{self.port()}\{self.config.ws_path}",
    self.config.auth_token,
  )
}

///|
/// 返回已拼接 `?token=<token>` 的 VS Code Remote Agent Host 地址（不含 `ws://` 前缀）。
pub fn AhpServer::vscode_address(self : AhpServer) -> String {
  append_token_to_url(
    "\{self.config.host}:\{self.port()}\{self.config.ws_path}",
    self.config.auth_token,
  )
}

///|
pub fn AhpServer::close(self : AhpServer) -> Unit {
  self.http_server.close()
}

///|
fn AhpServer::log(self : AhpServer, line : String) -> Unit {
  if self.config.on_log is Some(logger) {
    logger(line)
  }
}

///|
async fn send_json_response(
  conn : @http.ServerConnection,
  code : Int32,
  reason : String,
  body : Json,
) -> Unit {
  conn.send_response(
    code,
    reason,
    extra_headers={ "content-type": "application/json" },
  )
  conn.write_string(body.stringify())
  conn.end_response()
}

///|
async fn send_text_response(
  conn : @http.ServerConnection,
  code : Int32,
  reason : String,
  text : String,
) -> Unit {
  conn.send_response(
    code,
    reason,
    extra_headers={ "content-type": "text/plain; charset=utf-8" },
  )
  conn.write_string(text)
  conn.end_response()
}

///|
async fn AhpServer::handle_ws_upgrade(
  self : AhpServer,
  req : @http.Request,
  query : String?,
  conn : @http.ServerConnection,
) -> Unit {
  if !is_origin_allowed(req, self.config.allowed_origins) {
    let origin = req.headers
      .get(@http.CaseInsensitiveString("origin"))
      .unwrap_or("<none>")
    self.log("[ws] rejected 403 forbidden origin: \{origin}")
    send_text_response(conn, 403, "Forbidden", "forbidden origin\n")
    return
  }
  if !is_authorized(req, query, self.config.auth_token) {
    self.log("[ws] rejected 401 unauthorized")
    send_text_response(conn, 401, "Unauthorized", "unauthorized\n")
    return
  }
  let ws = @websocket.from_http_server(req, conn)
  defer ws.close()

  let conn_id = self.next_conn_id
  self.next_conn_id += 1
  self.log("[ws#\{conn_id}] connected")
  defer self.log("[ws#\{conn_id}] disconnected")

  let on_recv : ((String) -> Unit)? = if self.config.wire_tap {
    Some(frame => self.log("[ws#\{conn_id} <-] \{frame}"))
  } else {
    None
  }
  let on_send : ((String) -> Unit)? = if self.config.wire_tap {
    Some(frame => self.log("[ws#\{conn_id} ->] \{frame}"))
  } else {
    None
  }
  let endpoint = endpoint_from_websocket(ws, on_recv?, on_send?)
  // 隔离单个 WebSocket 连接的传输异常，避免异常冒泡打断 http_server.run_forever 监听循环
  self.host.serve_connection(endpoint) catch {
    err =>
      if @async.is_being_cancelled() {
        raise err
      } else {
        self.log("[ws#\{conn_id}] error: \{err}")
      }
  }
}

///|
async fn AhpServer::handle_http(
  self : AhpServer,
  req : @http.Request,
  conn : @http.ServerConnection,
) -> Unit {
  let (path, query) = split_path_and_query(req.path)
  if req.meth is Get && path == "/healthz" {
    let body = Json::object({
      "ok": Json::boolean(true),
      "serverSeq": Json::number(self.host.server_seq().to_double()),
    })
    send_json_response(conn, 200, "OK", body)
  } else if path == self.config.ws_path {
    self.handle_ws_upgrade(req, query, conn)
  } else {
    self.log("[http] 404 not found: \{path}")
    send_text_response(conn, 404, "Not Found", "not found\n")
  }
}

///|
/// 启动 HTTP/WebSocket 监听循环，并在宿主生命周期内托管后台任务组。
pub async fn AhpServer::run(self : AhpServer) -> Unit {
  self.host.with_background_group(async fn() {
    self.http_server.run_forever(async fn(req, _body, conn) {
      self.handle_http(req, conn)
    })
  })
}
