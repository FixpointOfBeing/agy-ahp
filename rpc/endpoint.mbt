///|
/// Method routing table wrapping `@moonjrpc.Methods`.
///
/// Register JSON-RPC requests (`call`) and notifications (`notice`) here, then
/// attach the router to an `Endpoint` (WebSocket, stdio lines, or in-memory frames).
pub struct Router {
  inner : @moonjrpc.Methods
}

///|
pub fn Router::new(on_error? : (String, Error) -> Unit) -> Router {
  Router::{ inner: @moonjrpc.Methods::new(on_error?) }
}

///|
/// Register a JSON-RPC request handler (has `id`, sends back `result` or `error`).
pub fn Router::call(
  self : Router,
  name : String,
  handler : async (Json?) -> Json,
) -> Unit {
  self.inner.call(name, handler)
}

///|
/// Register a JSON-RPC notification handler (no `id`, sends no response).
pub fn Router::notice(
  self : Router,
  name : String,
  handler : async (Json?) -> Unit,
) -> Unit {
  self.inner.notice(name, handler)
}

///|
/// Access the underlying `@moonjrpc.Methods` table when needed.
pub fn Router::methods(self : Router) -> @moonjrpc.Methods {
  self.inner
}

///|
/// Bidirectional JSON-RPC 2.0 endpoint wrapping `@peer.Peer`.
///
/// Works identically over:
/// - WebSocket (`Endpoint::from_websocket`) — for AHP (VS Code Agents Window)
/// - NDJSON lines (`Endpoint::from_lines`) — for ACP (`agy acp` stdio)
/// - In-memory frames (`Endpoint::new`) — for unit tests
pub struct Endpoint {
  peer : @peer.Peer
}

///|
/// Construct an `Endpoint` over any transport implementing `@peer.Frames`
/// (in MoonBit, `&@peer.Frames` is a trait object, like Rust's `Box<dyn Frames>`).
///
/// Defaults `batch=false` because both AHP 1.2.0 and ACP v1 exchange single
/// JSON-RPC 2.0 messages per frame/line.
pub fn Endpoint::new(
  frames : &@peer.Frames,
  router? : Router,
  timeout_ms~ : Int32? = Some(@peer.timeout_ms),
  batch~ : Bool = false,
) -> Endpoint {
  let methods = match router {
    Some(r) => r.inner
    None => @moonjrpc.Methods::new()
  }
  let peer = @peer.Peer::new(
    frames,
    methods=methods,
    timeout_ms=timeout_ms,
    batch=batch,
  )
  Endpoint::{ peer: peer }
}

///|
/// Construct an `Endpoint` over an established WebSocket connection.
pub fn Endpoint::from_websocket(
  conn : @websocket.Conn,
  router? : Router,
  on_recv? : (String) -> Unit,
  on_send? : (String) -> Unit,
  timeout_ms~ : Int32? = Some(@peer.timeout_ms),
  batch~ : Bool = false,
) -> Endpoint {
  let frames = WsFrames::new(conn, on_recv?, on_send?)
  Endpoint::new(frames, router?, timeout_ms=timeout_ms, batch=batch)
}

///|
/// Construct an `Endpoint` over line-delimited JSON streams (e.g. ACP stdio).
pub fn Endpoint::from_lines(
  reader : &@io.Reader,
  writer : &@io.Writer,
  router? : Router,
  limit~ : Int32 = @peer.limit,
  timeout_ms~ : Int32? = Some(@peer.timeout_ms),
  batch~ : Bool = false,
) -> Endpoint {
  let frames = @peer.lines(reader, writer, limit=limit)
  Endpoint::new(frames, router?, timeout_ms=timeout_ms, batch=batch)
}

///|
/// Drive the inbound message loop until the peer closes or this task is cancelled.
pub async fn Endpoint::run(self : Endpoint) -> Unit {
  self.peer.run()
}

///|
/// Send a JSON-RPC request and await its result.
/// Pass `timeout_ms` to override this endpoint's default timeout for one call.
pub async fn Endpoint::call(
  self : Endpoint,
  name : String,
  params? : Json,
  timeout_ms? : Int32,
) -> Json {
  match timeout_ms {
    Some(ms) => self.peer.call(name, params?, timeout_ms=Some(ms))
    None => self.peer.call(name, params?)
  }
}

///|
/// Send a JSON-RPC notification (fire-and-forget, serialized by peer's write mutex).
pub async fn Endpoint::notify(
  self : Endpoint,
  name : String,
  params? : Json,
) -> Unit {
  self.peer.notify(name, params?)
}
