///|
/// `Endpoint` 支持的底层帧传输枚举
/// - `WebSocket`：AHP（VS Code Agents Window）
/// - `Memory`：单元测试用的内存通道
/// - `Lines`：ACP（`agy acp` stdio 按行分隔的 NDJSON，复用 `@peer.lines` 的缓冲拆行）
priv enum Transport {
  WebSocket(WsFrames)
  Memory(MemoryFrames)
  Lines(&@peer.Frames)
}

///|
async fn Transport::read(self : Transport) -> String? {
  match self {
    WebSocket(ws) => ws.read()
    Memory(mem) => mem.recv_raw()
    Lines(lines) => lines.read()
  }
}

///|
async fn Transport::write(self : Transport, text : String) -> Unit {
  match self {
    WebSocket(ws) => ws.write(text)
    Memory(mem) => mem.send_raw(text)
    Lines(lines) => lines.write(text)
  }
}

///|
/// 一条双向 JSON-RPC 2.0 连接。
/// - `endpoint.mbt`：连接结构体、构造与通用发送（`notify`）
/// - `client.mbt`：主动发 Request 并等回包（`call` 与 `waiting` 表）
/// - `receive.mbt`：收消息主循环、解析与分发（`run`）
pub struct Endpoint {
  priv transport : Transport
  priv timeout_ms : Int32?
  // 写互斥锁：防止多个并发协程同时往同一条连接写帧导致内容交错（类似 Rust 的 tokio::sync::Mutex）
  priv write_lock : @async.Mutex
  // 等待另一端回复的请求表：key 为 id.key()，类似 Rust 的 HashMap<String, PendingCall>
  priv waiting : Map[String, PendingCall]
  priv mut next_id : Int64
  priv mut closed : Bool
}

///|
fn Endpoint::from_transport(
  transport : Transport,
  timeout_ms : Int32?,
) -> Endpoint {
  Endpoint::{
    transport,
    timeout_ms,
    write_lock: @async.Mutex::Mutex(),
    waiting: {},
    next_id: 0,
    closed: false,
  }
}

///|
/// 基于已建立的 WebSocket 连接创建 `Endpoint`（用于 AHP 服务端/客户端）。
pub fn Endpoint::from_websocket(
  conn : @websocket.Conn,
  on_recv? : (String) -> Unit,
  on_send? : (String) -> Unit,
  timeout_ms~ : Int32? = Some(@peer.timeout_ms),
) -> Endpoint {
  let ws = WsFrames::new(conn, on_recv?, on_send?)
  Endpoint::from_transport(Transport::WebSocket(ws), timeout_ms)
}

///|
/// 基于内存通道创建 `Endpoint`（用于单元测试）。
pub fn Endpoint::from_memory(
  frames : MemoryFrames,
  timeout_ms~ : Int32? = Some(@peer.timeout_ms),
) -> Endpoint {
  Endpoint::from_transport(Transport::Memory(frames), timeout_ms)
}

///|
/// 基于按行分隔的输入/输出流创建 `Endpoint`（用于 ACP stdio NDJSON）。
pub fn Endpoint::from_lines(
  reader : &@io.Reader,
  writer : &@io.Writer,
  limit~ : Int32 = @peer.limit,
  timeout_ms~ : Int32? = Some(@peer.timeout_ms),
) -> Endpoint {
  let lines = @peer.lines(reader, writer, limit~)
  Endpoint::from_transport(Transport::Lines(lines), timeout_ms)
}

///|
/// 加锁发送一条 JSON-RPC 2.0 消息。
async fn Endpoint::send_message(
  self : Endpoint,
  msg : @moonjrpc.Message,
) -> Unit {
  self.write_lock.acquire()
  defer self.write_lock.release()
  self.transport.write(msg.to_json().stringify())
}

///|
/// 在后台任务中回复单条消息，避免读循环被慢写端阻塞造成死锁。
fn Endpoint::send_in_bg(
  self : Endpoint,
  group : @async.TaskGroup[Unit],
  msg : @moonjrpc.Message,
) -> Unit {
  group.spawn_bg(allow_failure=true, async fn() { self.send_message(msg) })
}

///|
/// 发送一条 JSON-RPC 通知（无 `id`，不等待回复；客户端与服务端通用）。
pub async fn Endpoint::notify(
  self : Endpoint,
  name : String,
  params? : Json,
) -> Unit {
  if self.closed {
    raise @moonjrpc.Closed(name~)
  }
  self.send_message(@moonjrpc.Message::Notice(name~, params~))
}
