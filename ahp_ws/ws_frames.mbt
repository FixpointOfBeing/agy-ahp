///|
/// WebSocket 帧传输层（实现 `@peer.Frames` trait，对标官方 Rust `ahp-ws`）。

///|
/// 将 `@websocket.Conn` 包装为 JSON-RPC 帧流，支持可选的收发原始报文抓包钩子。
pub struct WsFrames {
  conn : @websocket.Conn
  on_recv : ((String) -> Unit)?
  on_send : ((String) -> Unit)?
}

///|
pub fn WsFrames::new(
  conn : @websocket.Conn,
  on_recv? : (String) -> Unit,
  on_send? : (String) -> Unit,
) -> WsFrames {
  WsFrames::{ conn, on_recv, on_send }
}

///|
pub async fn WsFrames::read(self : WsFrames) -> String? {
  let msg = self.conn.recv() catch {
    @websocket.ConnectionClosed(_, _) => return None
    err => raise err
  }
  // 非法 UTF-8 时返回空串，让上层 JSON 解析统一按规范回复 -32700 (Parse error)
  let text = msg.read_all().text() catch { _ => "" }
  if self.on_recv is Some(hook) {
    hook(text)
  }
  Some(text)
}

///|
pub async fn WsFrames::write(self : WsFrames, text : String) -> Unit {
  if self.on_send is Some(hook) {
    hook(text)
  }
  self.conn.send_text(text)
}

///|
pub impl @peer.Frames for WsFrames with fn read(self : WsFrames) -> String? {
  self.read()
}

///|
pub impl @peer.Frames for WsFrames with fn write(
  self : WsFrames,
  text : String,
) -> Unit {
  self.write(text)
}

///|
/// 基于已建立的 WebSocket 连接创建 JSON-RPC `@rpc.Endpoint`。
pub fn endpoint_from_websocket(
  conn : @websocket.Conn,
  on_recv? : (String) -> Unit,
  on_send? : (String) -> Unit,
  timeout_ms~ : Int32? = Some(@peer.timeout_ms),
) -> @rpc.Endpoint {
  let ws = WsFrames::new(conn, on_recv?, on_send?)
  @rpc.Endpoint::from_frames((ws : &@peer.Frames), timeout_ms~)
}
