///|
/// 服务端侧 HTTP `/healthz` 与 WebSocket `/ahp` 传输宿主（默认端口 `18765`，避开 AnkiConnect 的 `8765`）。

///|
pub let default_port : Int = 18765

///|
pub let default_ws_path : String = "/ahp"

///|
/// AHP HTTP/WebSocket 监听配置。
pub(all) struct ServerConfig {
  host : String
  port : Int
  ws_path : String
  auth_token : String?
  on_log : ((String) -> Unit)?
}

///|
/// 返回默认监听配置（`127.0.0.1:18765`，路径 `/ahp`，无鉴权）。
pub fn ServerConfig::default(on_log? : (String) -> Unit) -> ServerConfig {
  ServerConfig::{
    host: "127.0.0.1",
    port: default_port,
    ws_path: default_ws_path,
    auth_token: None,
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
fn is_authorized(
  req : @http.Request,
  query : String?,
  expected_token : String?,
) -> Bool {
  guard expected_token is Some(expected) else { return true }
  let header_key = @http.CaseInsensitiveString("authorization")
  let provided : String? = match req.headers.get(header_key) {
    Some(val) if val.has_prefix("Bearer ") => Some(val[7:].to_owned())
    _ =>
      match query {
        Some(q) => extract_query_param(q, "token")
        None => None
      }
  }
  provided == Some(expected)
}

///|
/// 承载 `/healthz` 与 `/ahp` WebSocket 升级的服务实例。
pub struct AhpServer {
  priv http_server : @http.Server
  priv config : ServerConfig
  priv host : @ahp_host.AhpHost
  priv mut next_conn_id : Int
}

///|
/// 绑定本地端口并创建 `AhpServer`（端口传 `0` 可由操作系统自动分配空闲端口）。
pub async fn AhpServer::bind(
  config : ServerConfig,
  host : @ahp_host.AhpHost,
) -> AhpServer {
  let addr = @socket.Addr::parse("\{config.host}:\{config.port}")
  let http_server = @http.Server::Server(addr, reuse_addr=true)
  AhpServer::{ http_server, config, host, next_conn_id: 1 }
}

///|
pub fn AhpServer::port(self : AhpServer) -> Int {
  self.http_server.addr.port()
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
  if !is_authorized(req, query, self.config.auth_token) {
    send_text_response(conn, 401, "Unauthorized", "unauthorized\n")
    return
  }
  let ws = @websocket.from_http_server(req, conn)
  defer ws.close()

  let conn_id = self.next_conn_id
  self.next_conn_id += 1
  self.log("[ws#\{conn_id}] connected")
  defer self.log("[ws#\{conn_id}] disconnected")

  let endpoint = endpoint_from_websocket(
    ws,
    on_recv=frame => self.log("[ws#\{conn_id} <-] \{frame}"),
    on_send=frame => self.log("[ws#\{conn_id} ->] \{frame}"),
  )
  self.host.serve_connection(endpoint)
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
