///|
/// WebSocket 帧读写封装：每条 WebSocket 文本消息对应一帧 JSON-RPC 2.0 报文。
/// 可选的 `on_recv` / `on_send` 回调用于原始报文抓包日志，不影响协议行为。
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
  WsFrames::{ conn: conn, on_recv: on_recv, on_send: on_send }
}

///|
/// 读取下一条 WebSocket 文本帧；另一端正常关闭连接时返回 `None`。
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
/// 发送一条 WebSocket 文本帧。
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
