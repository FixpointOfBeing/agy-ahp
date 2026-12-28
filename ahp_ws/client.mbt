///|
/// 客户端侧 WebSocket 拨号与结构化生命周期封装。

///|
/// 连接远端 AHP WebSocket 服务端并返回底层连接与 `@ahp_client.AhpClient`。
/// 若传入 `auth_token`，自动附加 `Authorization: Bearer <token>` 握手头。
pub async fn connect_client(
  url : String,
  client_id~ : String = "ahp-ws-client",
  auth_token? : String,
  on_recv? : (String) -> Unit,
  on_send? : (String) -> Unit,
  timeout_ms~ : Int32? = Some(@peer.timeout_ms),
) -> (@websocket.Conn, @ahp_client.AhpClient) {
  let ws = match auth_token {
    Some(token) =>
      @websocket.connect(url, headers={ "authorization": "Bearer \{token}" })
    None => @websocket.connect(url)
  }
  let ep = endpoint_from_websocket(ws, on_recv?, on_send?, timeout_ms~)
  (ws, @ahp_client.AhpClient::from_endpoint(ep, client_id~))
}

///|
/// 结构化并发客户端入口：自动建立 WebSocket 连接、启动后台读循环，并在 `body` 返回后优雅关闭连接。
pub async fn with_ws_client(
  url : String,
  client_id~ : String = "ahp-ws-client",
  auth_token? : String,
  on_action? : async (@ahp.ActionEnvelope) -> Unit,
  on_notification? : async (String, Json?) -> Unit,
  on_recv? : (String) -> Unit,
  on_send? : (String) -> Unit,
  timeout_ms~ : Int32? = Some(@peer.timeout_ms),
  body : async (@ahp_client.AhpClient) -> Unit,
) -> Unit {
  let (ws, client) = connect_client(
    url,
    client_id~,
    auth_token?,
    on_recv?,
    on_send?,
    timeout_ms~,
  )
  // defer ws.close() 必须位于 with_task_group 外层：
  // 确保后台 client.run() 读循环先被取消退出，再关闭底层 socket，避免 EBADF 竞态。
  defer ws.close()
  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() {
      client.run(on_action?, on_notification?)
    })
    body(client)
    ws.send_close() catch {
      _ => ()
    }
    group.return_immediately(())
  })
}
