///|
/// 在本地回环随机端口上启动一个 `AhpServer` 并运行测试体，结束后立即停止监听循环。
async fn with_test_server(
  auth_token? : String,
  on_log? : (String) -> Unit,
  mock_chunk_delay_ms? : Int = 0,
  test_body : async (Int) -> Unit,
) -> Unit {
  let host = @bridge.AhpHost::new_mock(
    default_directory="file:///workspace",
    mock_chunk_delay_ms~,
  )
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

///|
async test "WebSocket /ahp streams M2 mock chat reply end-to-end" {
  with_test_server(mock_chunk_delay_ms=0, async fn(port) {
    let ws = @websocket.connect("ws://127.0.0.1:\{port}/ahp")
    let client = @rpc.Endpoint::from_websocket(ws, timeout_ms=Some(2000))
    let notices : @aqueue.Queue[(String, Json?)] = @aqueue.Queue(kind=Unbounded)

    @async.with_task_group(async fn(group) {
      group.spawn_bg(no_wait=true, async fn() {
        client.run(
          on_notify=(meth, params) => { let _ = notices.try_put((meth, params)) },
        )
      })

      let _ = client.call(
        "initialize",
        params=Json::object({
          "channel": Json::string("ahp-root://"),
          "clientId": Json::string("ws-m2-client"),
          "protocolVersions": Json::array([Json::string("1.0.0")]),
          "initialSubscriptions": Json::array([Json::string("ahp-root://")]),
        }),
      )
      let _ = client.call(
        "createSession",
        params=Json::object({ "channel": Json::string("ahp-session:/ws-1") }),
      )
      let sub_s = client.call(
        "subscribe",
        params=Json::object({ "channel": Json::string("ahp-session:/ws-1") }),
      )
      guard sub_s is Object(so) &&
        so.get("snapshot") is Some(Object(sn)) &&
        sn.get("state") is Some(Object(st)) &&
        st.get("defaultChat") is Some(String(chat_uri)) else {
        abort("missing defaultChat")
      }
      let _ = client.call(
        "subscribe",
        params=Json::object({ "channel": Json::string(chat_uri) }),
      )

      client.notify(
        "dispatchAction",
        params=Json::object({
          "channel": Json::string(chat_uri),
          "clientSeq": Json::number(1.0),
          "action": Json::object({
            "type": Json::string("chat/turnStarted"),
            "turnId": Json::string("ws-turn-1"),
            "startedAt": Json::string("2026-12-27T13:15:00.000Z"),
            "message": Json::object({
              "text": Json::string("ping over ws"),
              "origin": Json::object({ "kind": Json::string("user") }),
            }),
          }),
        }),
      )

      let mut saw_delta = false
      let mut saw_complete = false
      for ;; {
        let (meth, params) = notices.get()
        if meth == "action" &&
          params is Some(Object(env_o)) &&
          env_o.get("action") is Some(Object(act_o)) &&
          act_o.get("type") is Some(String(t)) {
          if t == "chat/delta" {
            saw_delta = true
          } else if t == "chat/turnComplete" {
            saw_complete = true
            break
          }
        }
      }
      assert_true(saw_delta)
      assert_true(saw_complete)

      ws.send_close()
      ws.close()
      group.return_immediately(())
    })
  })
}
