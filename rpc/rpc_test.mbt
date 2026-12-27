///|
/// 启动一对直连的内存 Endpoint（server + client），运行 `test_body(client)`，
/// 结束后关闭双方内存通道让后台收消息循环自然退出。
async fn run_with_test_server(
  on_request? : async (String, Json?) -> Json,
  on_notify? : async (String, Json?) -> Unit,
  test_body : async (@rpc.Endpoint) -> Unit,
) -> Unit {
  let (client_frames, server_frames) = @rpc.memory_frames_pair()
  let client = @rpc.Endpoint::from_memory(client_frames, timeout_ms=Some(2000))
  let server = @rpc.Endpoint::from_memory(server_frames, timeout_ms=Some(2000))

  // `@async.with_task_group` 创建一个结构化并发任务组（类似 Rust 的 JoinSet / tokio_scoped）：
  // 组内 `spawn_bg` 启动的后台协程会并行运行，退出块时保证全部结束、不泄漏协程。
  @async.with_task_group(async fn(group) {
    group.spawn_bg(async fn() { server.run(on_request?, on_notify?) })
    group.spawn_bg(async fn() { client.run() })
    defer {
      client_frames.close()
      server_frames.close()
    }
    test_body(client)
  })
}

///|
/// 调用一个预期会返回 JSON-RPC 错误的方法，并返回其 `Failure`。
async fn expect_rpc_failure(
  client : @rpc.Endpoint,
  name : String,
  params? : Json,
) -> @moonjrpc.Failure {
  let result : @moonjrpc.Failure? = try {
    let _ = client.call(name, params?)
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
async test "client call dispatches via match and returns result" {
  run_with_test_server(
    on_request=(meth, params) => {
      match meth {
        "ping" => {
          guard params is Some(Object(obj)) else {
            @rpc.invalid_params_error("expected object for ping")
          }
          guard obj.get("channel") is Some(String(ch)) else {
            @rpc.invalid_params_error("missing string field channel")
          }
          Json::object({ "pong": Json::string(ch) })
        }
        _ => @rpc.method_not_found_error(meth)
      }
    },
    async fn(client) {
      let res = client.call(
        "ping",
        params=Json::object({ "channel": Json::string("ahp-root://") }),
      )
      assert_eq(res, Json::object({ "pong": Json::string("ahp-root://") }))
    },
  )
}

///|
async test "invalid params and unknown method return standard JSON-RPC errors" {
  run_with_test_server(
    on_request=(meth, params) => {
      match meth {
        "ping" => {
          guard params is Some(Object(obj)) else {
            @rpc.invalid_params_error("expected object")
          }
          guard obj.get("channel") is Some(String(_)) else {
            @rpc.invalid_params_error("missing channel")
          }
          Json::null()
        }
        _ => @rpc.method_not_found_error(meth)
      }
    },
    async fn(client) {
      let bad_params = expect_rpc_failure(
        client,
        "ping",
        params=Json::object({}),
      )
      assert_eq(bad_params.code, @rpc.invalid_params)

      let unknown = expect_rpc_failure(client, "doesNotExist")
      assert_eq(unknown.code, @rpc.method_not_found)
    },
  )
}

///|
async test "AHP unsupported_protocol_version error carries supportedVersions" {
  run_with_test_server(
    on_request=(meth, _params) => {
      match meth {
        "initialize" =>
          @rpc.unsupported_protocol_version_error(["1.2.0", "1.1.0"])
        _ => @rpc.method_not_found_error(meth)
      }
    },
    async fn(client) {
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
    },
  )
}

///|
async test "client notification is delivered to server in order" {
  let received_channels : Array[String] = []
  run_with_test_server(
    on_request=(meth, _params) => {
      match meth {
        // 用 ping 作为屏障：服务端会先处理完前面的通知，再处理后面的请求
        "ping" => Json::null()
        _ => @rpc.method_not_found_error(meth)
      }
    },
    on_notify=fn(meth, params) {
      match meth {
        "unsubscribe" =>
          if params is Some(Object(obj)) {
            if obj.get("channel") is Some(String(ch)) {
              received_channels.push(ch)
            }
          }
        _ => ()
      }
    },
    async fn(client) {
      client.notify(
        "unsubscribe",
        params=Json::object({ "channel": Json::string("ahp-session:/s1") }),
      )
      let _ = client.call("ping")
      assert_eq(received_channels, ["ahp-session:/s1"])
    },
  )
}

///|
async test "Endpoint rejects malformed JSON (-32700) and batch arrays (-32600)" {
  let (raw_client, server_frames) = @rpc.memory_frames_pair()
  let server = @rpc.Endpoint::from_memory(server_frames)

  let batch =
    #|[{"jsonrpc":"2.0","id":1,"method":"ping"}]
  @async.with_task_group(async fn(group) {
    group.spawn_bg(async fn() { server.run() })
    defer {
      raw_client.close()
      server_frames.close()
    }

    raw_client.send_raw("{not valid json")
    guard raw_client.recv_raw() is Some(parse_reply) else {
      abort("expected parse error reply")
    }
    assert_true(parse_reply.contains("-32700"))

    raw_client.send_raw(batch)
    guard raw_client.recv_raw() is Some(batch_reply) else {
      abort("expected invalid request reply")
    }
    assert_true(batch_reply.contains("-32600"))
  })
}

///|
async test "bidirectional request during in-flight call does not deadlock" {
  // 模拟 ACP 真实场景：客户端发 session/prompt 等待回复期间，
  // 服务端反向发 session/request_permission 询问权限，客户端批准后服务端才完成 prompt。
  let (client_frames, server_frames) = @rpc.memory_frames_pair()
  let client = @rpc.Endpoint::from_memory(client_frames, timeout_ms=Some(2000))
  let server = @rpc.Endpoint::from_memory(server_frames, timeout_ms=Some(2000))

  @async.with_task_group(async fn(group) {
    group.spawn_bg(async fn() {
      server.run(
        on_request=async fn(meth, _params) {
          match meth {
            "session/prompt" => {
              let decision = server.call(
                "session/request_permission",
                params=Json::object({ "tool": Json::string("run_command") }),
              )
              Json::object({
                "stopReason": Json::string("end_turn"),
                "decision": decision,
              })
            }
            _ => @rpc.method_not_found_error(meth)
          }
        },
      )
    })
    group.spawn_bg(async fn() {
      client.run(
        on_request=(meth, _params) => {
          match meth {
            "session/request_permission" =>
              Json::object({ "outcome": Json::string("allow") })
            _ => @rpc.method_not_found_error(meth)
          }
        },
      )
    })
    defer {
      client_frames.close()
      server_frames.close()
    }

    let res = client.call("session/prompt", params=Json::object({}))
    assert_eq(
      res,
      Json::object({
        "stopReason": Json::string("end_turn"),
        "decision": Json::object({ "outcome": Json::string("allow") }),
      }),
    )
  })
}

///|
/// 接收一个 HTTP 连接并升级为 WebSocket，再运行 `Endpoint` 处理请求。
async fn serve_one_ws(
  http_server : @http.Server,
  on_recv? : (String) -> Unit,
  on_send? : (String) -> Unit,
  handle : async (@rpc.Endpoint) -> Unit,
) -> Unit {
  let (http_conn, _) = http_server.accept()
  defer http_conn.close()
  let req = http_conn.read_request()
  let ws = @websocket.from_http_server(req, http_conn)
  defer ws.close()
  let ep = @rpc.Endpoint::from_websocket(ws, on_recv?, on_send?)
  handle(ep)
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

  // `@async.with_task_group`：同时跑服务端与客户端收消息循环；
  // 用 `no_wait=true` + `return_immediately(())` 让断言结束后立刻取消后台读循环。
  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() {
      serve_one_ws(
        http_server,
        on_recv=text => recv_log.push(text),
        on_send=text => send_log.push(text),
        async fn(server_ep) {
          // 直接在 `server_ep.run(...)` 里用 `server_ep.notify(...)`，不再需要 `Ref` 绕弯
          server_ep.run(
            on_request=async fn(meth, _params) {
              match meth {
                "initialize" => {
                  server_ep.notify("root/sessionAdded", params=Json::object({}))
                  Json::object({ "protocolVersion": Json::string("1.2.0") })
                }
                _ => @rpc.method_not_found_error(meth)
              }
            },
          )
        },
      )
    })

    let ws_client = @websocket.connect(
      "ws://127.0.0.1:\{http_server.addr.port()}/ahp",
    )
    let client = @rpc.Endpoint::from_websocket(ws_client, timeout_ms=Some(2000))
    group.spawn_bg(no_wait=true, async fn() {
      client.run(
        on_notify=fn(meth, _params) {
          match meth {
            "root/sessionAdded" => client_notices.push("added")
            _ => ()
          }
        },
      )
    })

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
