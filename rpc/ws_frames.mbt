///|
/// WebSocket adapter implementing `@peer.Frames` for `moonbitstack/moonjrpc`.
///
/// Each WebSocket message carries one JSON-RPC 2.0 frame. Optional `on_recv`
/// and `on_send` wire-tap callbacks let servers/tools inspect raw JSON-RPC
/// traffic without altering framing behavior.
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
pub impl @peer.Frames for WsFrames with fn read(self : WsFrames) -> String? {
  let msg = self.conn.recv() catch {
    @websocket.ConnectionClosed(_, _) => return None
    err => raise err
  }
  let text = msg.read_all().text() catch { _ => "\u{FFFD}" }
  if self.on_recv is Some(hook) {
    hook(text)
  }
  Some(text)
}

///|
pub impl @peer.Frames for WsFrames with fn write(
  self : WsFrames,
  text : String,
) -> Unit {
  if self.on_send is Some(hook) {
    hook(text)
  }
  self.conn.send_text(text)
}
