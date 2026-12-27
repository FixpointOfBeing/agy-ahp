///|
/// 在本地回环随机端口上启动一个 `AhpServer` 并运行测试体，结束后立即停止监听循环。
async fn with_test_server(
  auth_token? : String,
  on_log? : (String) -> Unit,
  test_body : async (Int) -> Unit,
) -> Unit {
  let host = @bridge.AhpHost::new_mock(default_directory="file:///workspace")
  let config = @server.ServerConfig::{
    host: "127.0.0.1",
    port: 0,
    ws_path: "/ahp",
    auth_token,
    on_log,
  }
  let srv = @server.AhpServer::bind(config, host)
  let port = srv.port()

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { srv.run() })
    test_body(port)
    group.return_immediately(())
  })
}

///|
async test "GET /healthz returns ok JSON and unknown paths return 404" {
  with_test_server(async fn(port) {
    let (res, body) = @http.get("http://127.0.0.1:\{port}/healthz")
    assert_eq(res.code, 200)
    let parsed = @json.parse(body.text())
    assert_eq(
      parsed,
      Json::object({
        "ok": Json::boolean(true),
        "serverSeq": Json::number(0.0),
      }),
    )

    let (missing, _) = @http.get("http://127.0.0.1:\{port}/unknown")
    assert_eq(missing.code, 404)
  })
}

///|
async test "WebSocket /ahp completes M1 handshake and records wire-tap logs" {
  let logs : Array[String] = []
  with_test_server(
    on_log=line => logs.push(line),
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/ahp")
      let client = @rpc.Endpoint::from_websocket(ws, timeout_ms=Some(2000))

      @async.with_task_group(async fn(group) {
        group.spawn_bg(no_wait=true, async fn() { client.run() })

        // 1. ping（握手前即可调用）
        let pong = client.call(
          "ping",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        assert_eq(pong, Json::null())

        // 2. initialize（带初始订阅 ahp-root://）
        let init_res = client.call(
          "initialize",
          params=Json::object({
            "channel": Json::string("ahp-root://"),
            "clientId": Json::string("vscode-agents-test"),
            "protocolVersions": Json::array([
              Json::string("1.2.0"),
              Json::string("1.1.0"),
            ]),
            "initialSubscriptions": Json::array([Json::string("ahp-root://")]),
          }),
        )
        guard init_res is Object(init_obj) else {
          abort("expected object initialize result")
        }
        assert_eq(init_obj.get("protocolVersion"), Some(Json::string("1.2.0")))

        // 3. listSessions
        let sessions = client.call(
          "listSessions",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        assert_eq(sessions, Json::object({ "items": Json::array([]) }))

        // 4. subscribe & unsubscribe
        let sub = client.call(
          "subscribe",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        assert_true(sub is Object(_))
        client.notify(
          "unsubscribe",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        let _ = client.call(
          "ping",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )

        ws.send_close()
        ws.close()
        group.return_immediately(())
      })
    },
  )

  // 验证抓包日志记录了连接、收帧（<-）与发帧（->）
  assert_true(logs.iter().any(line => line.contains("[ws#1] connected")))
  assert_true(logs.iter().any(line => line.contains("[ws#1 <-]")))
  assert_true(logs.iter().any(line => line.contains("[ws#1 ->]")))
}

///|
async test "WebSocket /ahp enforces optional bearer or query auth token" {
  with_test_server(
    auth_token="secret-42",
    async fn(port) {
      // 未携带令牌时升级被 401 拒绝
      let rejected : Bool = try {
        let ws = @websocket.connect("ws://127.0.0.1:\{port}/ahp")
        ws.close()
        false
      } catch {
        @websocket.HandshakeRejected(_, resp) => resp.code == 401
        _ => false
      }
      assert_true(rejected)

      // 通过 ?token= 鉴权成功
      let ws_query = @websocket.connect(
        "ws://127.0.0.1:\{port}/ahp?token=secret-42",
      )
      let c1 = @rpc.Endpoint::from_websocket(ws_query, timeout_ms=Some(2000))
      @async.with_task_group(async fn(group) {
        group.spawn_bg(no_wait=true, async fn() { c1.run() })
        let pong = c1.call(
          "ping",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        assert_eq(pong, Json::null())
        ws_query.send_close()
        ws_query.close()
        group.return_immediately(())
      })

      // 通过 Authorization: Bearer 鉴权成功
      let ws_header = @websocket.connect(
        "ws://127.0.0.1:\{port}/ahp",
        headers={ "authorization": "Bearer secret-42" },
      )
      let c2 = @rpc.Endpoint::from_websocket(ws_header, timeout_ms=Some(2000))
      @async.with_task_group(async fn(group) {
        group.spawn_bg(no_wait=true, async fn() { c2.run() })
        let pong = c2.call(
          "ping",
          params=Json::object({ "channel": Json::string("ahp-root://") }),
        )
        assert_eq(pong, Json::null())
        ws_header.send_close()
        ws_header.close()
        group.return_immediately(())
      })
    },
  )
}
