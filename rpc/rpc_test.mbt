///|
/// Start a mock in-memory server (using `server_router`) and a connected client,
/// run `test_body(client)`, then close both ends so the background loops exit.
async fn run_with_test_server(
  server_router : @rpc.Router,
  test_body : async (@rpc.Endpoint) -> Unit,
) -> Unit {
  // 1. Create an in-memory cable between client and server
  let (client_frames, server_frames) = @rpc.memory_frames_pair()
  let client = @rpc.Endpoint::new(client_frames, timeout_ms=Some(2000))
  let server = @rpc.Endpoint::new(
    server_frames,
    router=server_router,
    timeout_ms=Some(2000),
  )

  // 2. `@async.with_task_group` 创建一个结构化并发任务组（类似 Rust 的 JoinSet / tokio_scoped）：
  //    组内 `spawn_bg` 启动的所有后台协程会并行运行，退出块时保证全部结束、不泄漏协程。
  @async.with_task_group(async fn(group) {
    group.spawn_bg(() => server.run())
    group.spawn_bg(() => client.run())
    defer {
      // 关闭双向内存通道，让上面两个 `run()` 读到 EOF 后自然退出
      client_frames.close()
      server_frames.close()
    }
    test_body(client)
  })
}

///|
/// Call an RPC method that is expected to fail and return its `Failure`.
async fn expect_rpc_failure(
  client : @rpc.Endpoint,
  name : String,
  params? : Json,
) -> @moonjrpc.Failure {
  let result : @moonjrpc.Failure? = try {
    ignore(client.call(name, params?))
    None
  } catch {
    @moonjrpc.Failed(failure) => Some(failure)
    err => abort("unexpected non-RPC error: \{err}")
  }
  match result {
    Some(failure) => failure
    None => abort("expected RPC call '\{name}' to fail, but it succeeded")
  }
}

///|
test "error codes match JSON-RPC 2.0 and AHP specifications" {
  assert_eq(@rpc.parse_error, -32700)
  assert_eq(@rpc.invalid_request, -32600)
  assert_eq(@rpc.method_not_found, -32601)
  assert_eq(@rpc.invalid_params, -32602)
  assert_eq(@rpc.internal_error, -32603)
  assert_eq(@rpc.session_not_found, -32001)
  assert_eq(@rpc.provider_not_found, -32002)
  assert_eq(@rpc.unsupported_protocol_version, -32005)
  assert_eq(@rpc.auth_required, -32007)
  assert_eq(@rpc.not_found, -32008)
  assert_eq(@rpc.permission_denied, -32009)
}

///|
async test "client call invokes server handler and returns result" {
  let router = @rpc.Router::new()
  router.call("ping", params => {
    guard params is Some(Object(obj)) else {
      @rpc.invalid_params_error("expected object for ping")
    }
    guard obj.get("channel") is Some(String(ch)) else {
      @rpc.invalid_params_error("missing string field channel")
    }
    Json::object({ "pong": Json::string(ch) })
  })

  run_with_test_server(router, async fn(client) {
    let res = client.call(
      "ping",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    assert_eq(res, Json::object({ "pong": Json::string("ahp-root://") }))
  })
}

///|
async test "invalid params and unknown method return standard JSON-RPC errors" {
  let router = @rpc.Router::new()
  router.call("ping", params => {
    guard params is Some(Object(obj)) else {
      @rpc.invalid_params_error("expected object")
    }
    guard obj.get("channel") is Some(String(_)) else {
      @rpc.invalid_params_error("missing channel")
    }
    Json::null()
  })

  run_with_test_server(router, async fn(client) {
    let bad_params = expect_rpc_failure(
      client,
      "ping",
      params=Json::object({}),
    )
    assert_eq(bad_params.code, @rpc.invalid_params)

    let unknown = expect_rpc_failure(client, "doesNotExist")
    assert_eq(unknown.code, @rpc.method_not_found)
  })
}

///|
async test "AHP unsupported_protocol_version error carries supportedVersions" {
  let router = @rpc.Router::new()
  router.call("initialize", _ => {
    @rpc.unsupported_protocol_version_error(["1.2.0", "1.1.0"])
  })

  run_with_test_server(router, async fn(client) {
    let err = expect_rpc_failure(client, "initialize")
    assert_eq(err.code, @rpc.unsupported_protocol_version)
    assert_eq(
      err.data,
      Some(
        Json::object({
          "supportedVersions": Json::array([
            Json::string("1.2.0"),
            Json::string("1.1.0"),
          ]),
        }),
      ),
    )
  })
}

///|
async test "client notification is delivered to server in order" {
  let received_channels : Array[String] = []
  let router = @rpc.Router::new()
  router.notice("unsubscribe", params => {
    if params is Some(Object(obj)) {
      if obj.get("channel") is Some(String(ch)) {
        received_channels.push(ch)
      }
    }
  })
  // Simple call used as a barrier: server processes the earlier notice first.
  router.call("ping", _ => Json::null())

  run_with_test_server(router, async fn(client) {
    client.notify(
      "unsubscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/s1") }),
    )
    ignore(client.call("ping"))
    assert_eq(received_channels, ["ahp-session:/s1"])
  })
}

///|
async test "Endpoint rejects batch arrays by default" {
  let server_router = @rpc.Router::new()
  server_router.call("ping", _ => Json::null())

  let (raw_client, server_frames) = @rpc.memory_frames_pair()
  let server = @rpc.Endpoint::new(server_frames, router=server_router)

  let batch =
    #|[{"jsonrpc":"2.0","id":1,"method":"ping"}]
  // `@async.with_task_group`：启动服务端收消息协程并与当前测试逻辑并行运行，退出时等待清理完毕
  @async.with_task_group(async fn(group) {
    group.spawn_bg(() => server.run())
    defer {
      raw_client.close()
      server_frames.close()
    }
    raw_client.send_raw(batch)
    guard raw_client.recv_raw() is Some(reply) else { abort("expected reply") }
    assert_true(reply.contains("-32600"))
  })
}

///|
/// Accept one HTTP connection on `http_server`, upgrade it to WebSocket,
/// and run an `Endpoint` until disconnected.
async fn serve_one_ws(
  http_server : @http.Server,
  router : @rpc.Router,
  on_recv? : (String) -> Unit,
  on_send? : (String) -> Unit,
  on_connect? : (@rpc.Endpoint) -> Unit,
) -> Unit {
  let (http_conn, _) = http_server.accept()
  defer http_conn.close()
  let req = http_conn.read_request()
  let ws = @websocket.from_http_server(req, http_conn)
  defer ws.close()
  let ep = @rpc.Endpoint::from_websocket(ws, router=router, on_recv?, on_send?)
  if on_connect is Some(hook) {
    hook(ep)
  }
  ep.run()
}

///|
async test "Endpoint over real loopback WebSocket with wire-tap hooks" {
  let http_server = @http.Server::Server(
    @socket.Addr::parse("127.0.0.1:0"),
    reuse_addr=true,
  )
  defer http_server.close()

  let recv_log : Array[String] = []
  let send_log : Array[String] = []
  let client_notices : Array[String] = []
  // 保存服务端连上后的 Endpoint，方便在回调里反向推通知（类似 Rust Rc<RefCell<Option<_>>>）
  let server_ep : Ref[@rpc.Endpoint?] = Ref(None)

  let server_router = @rpc.Router::new()
  server_router.call("initialize", async fn(_) {
    if server_ep.val is Some(ep) {
      ep.notify("root/sessionAdded", params=Json::object({}))
    }
    Json::object({ "protocolVersion": Json::string("1.2.0") })
  })

  let client_router = @rpc.Router::new()
  client_router.notice("root/sessionAdded", _ => client_notices.push("added"))

  // `@async.with_task_group`：同时跑服务端与客户端收消息循环；
  // 用 `no_wait=true` + `return_immediately(())` 让断言结束后立刻取消后台读循环。
  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, () => {
      serve_one_ws(
        http_server,
        server_router,
        on_recv=text => recv_log.push(text),
        on_send=text => send_log.push(text),
        on_connect=ep => server_ep.val = Some(ep),
      )
    })

    let ws_client = @websocket.connect(
      "ws://127.0.0.1:\{http_server.addr.port()}/ahp",
    )
    let client = @rpc.Endpoint::from_websocket(
      ws_client,
      router=client_router,
      timeout_ms=Some(2000),
    )
    group.spawn_bg(no_wait=true, () => client.run())

    let res = client.call("initialize", params=Json::object({}))
    assert_eq(res, Json::object({ "protocolVersion": Json::string("1.2.0") }))
    assert_eq(client_notices, ["added"])
    assert_eq(recv_log.length(), 1) // 服务端收到 1 条请求
    assert_eq(send_log.length(), 2) // 服务端发出 1 条通知 + 1 条回包

    ws_client.send_close()
    ws_client.close()
    group.return_immediately(())
  })
}
