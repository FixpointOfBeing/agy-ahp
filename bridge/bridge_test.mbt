///|
/// 在内存通道上启动一个 Mock `AhpHost`，供单元测试直接调用 AHP 方法。
async fn with_mock_host(
  test_body : async (@rpc.Endpoint) -> Unit,
) -> Unit {
  let host = @bridge.AhpHost::new_mock(default_directory="file:///workspace")
  let (client_frames, server_frames) = @rpc.memory_frames_pair()
  let client = @rpc.Endpoint::from_memory(client_frames, timeout_ms=Some(2000))
  let server = @rpc.Endpoint::from_memory(server_frames, timeout_ms=Some(2000))

  @async.with_task_group(async fn(group) {
    group.spawn_bg(async fn() { host.serve_connection(server) })
    group.spawn_bg(async fn() { client.run() })
    defer {
      client_frames.close()
      server_frames.close()
    }
    test_body(client)
  })
}

///|
async fn expect_failure(
  client : @rpc.Endpoint,
  meth : String,
  params? : Json,
) -> @moonjrpc.Failure {
  let result : @moonjrpc.Failure? = try {
    let _ = client.call(meth, params?)
    None
  } catch {
    @moonjrpc.Failed(failure) => Some(failure)
    err => abort("unexpected error: \{err}")
  }
  match result {
    Some(failure) => failure
    None => abort("expected '\{meth}' to fail")
  }
}

///|
async fn do_initialize(
  client : @rpc.Endpoint,
  versions? : Array[String] = ["1.2.0", "1.1.0", "1.0.0", "0.9.0"],
  initial_subscriptions? : Array[String] = ["ahp-root://"],
) -> Json {
  client.call(
    "initialize",
    params=Json::object({
      "channel": Json::string("ahp-root://"),
      "clientId": Json::string("test-client-1"),
      "protocolVersions": Json::array(versions.map(v => Json::string(v))),
      "initialSubscriptions": Json::array(
        initial_subscriptions.map(s => Json::string(s)),
      ),
    }),
  )
}

///|
async test "ping works before initialize and validates root channel" {
  with_mock_host(async fn(client) {
    let pong = client.call(
      "ping",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    assert_eq(pong, Json::null())

    let bad = expect_failure(
      client,
      "ping",
      params=Json::object({ "channel": Json::string("ahp-session:/s1") }),
    )
    assert_eq(bad.code, @rpc.invalid_params)
  })
}

///|
async test "commands other than ping require initialize first" {
  with_mock_host(async fn(client) {
    let err = expect_failure(
      client,
      "listSessions",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    assert_eq(err.code, -32000)
  })
}

///|
async test "initialize negotiates 1.2.0 and returns root snapshot with Mock Agent" {
  with_mock_host(async fn(client) {
    let res = do_initialize(client)
    guard res is Object(obj) else { abort("expected object initialize result") }
    assert_eq(obj.get("protocolVersion"), Some(Json::string("1.2.0")))
    assert_eq(obj.get("serverSeq"), Some(Json::number(0.0)))
    assert_eq(
      obj.get("defaultDirectory"),
      Some(Json::string("file:///workspace")),
    )
    guard obj.get("snapshots") is Some(Array(snaps)) else {
      abort("expected snapshots array")
    }
    assert_eq(snaps.length(), 1)
    guard snaps[0] is Object(snap) else { abort("expected snapshot object") }
    assert_eq(snap.get("resource"), Some(Json::string("ahp-root://")))
    assert_eq(snap.get("fromSeq"), Some(Json::number(0.0)))
  })
}

///|
async test "initialize rejects unsupported or malformed protocol versions" {
  with_mock_host(async fn(client) {
    let unsupported = expect_failure(
      client,
      "initialize",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "clientId": Json::string("c1"),
        "protocolVersions": Json::array([Json::string("2.0.0")]),
      }),
    )
    assert_eq(unsupported.code, @rpc.unsupported_protocol_version)
    assert_eq(
      unsupported.data,
      Some(
        Json::object({
          "supportedVersions": Json::array([
            Json::string("1.2.0"),
            Json::string("1.1.0"),
            Json::string("1.0.0"),
            Json::string("0.9.0"),
          ]),
        }),
      ),
    )

    let malformed = expect_failure(
      client,
      "initialize",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "clientId": Json::string("c1"),
        "protocolVersions": Json::array([Json::string("1.0-beta")]),
      }),
    )
    assert_eq(malformed.code, @rpc.invalid_params)
  })
}

///|
async test "listSessions, subscribe, unsubscribe, and unknown methods" {
  with_mock_host(async fn(client) {
    let _ = do_initialize(client, initial_subscriptions=[])

    // listSessions 返回空列表
    let sessions = client.call(
      "listSessions",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    assert_eq(sessions, Json::object({ "items": Json::array([]) }))

    // subscribe ahp-root:// 返回 snapshot
    let sub = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    guard sub is Object(sub_obj) else { abort("expected subscribe object") }
    assert_true(sub_obj.get("snapshot") is Some(Object(_)))

    // subscribe 未知频道返回 SessionNotFound (-32001)
    let missing = expect_failure(
      client,
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/nope") }),
    )
    assert_eq(missing.code, @rpc.session_not_found)

    // subscribe 携带 flowControl 返回 InvalidParams (-32602)
    let windowed = expect_failure(
      client,
      "subscribe",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "flowControl": Json::object({}),
      }),
    )
    assert_eq(windowed.code, @rpc.invalid_params)

    // unsubscribe 通知不报错，随后 ping 仍正常返回
    client.notify(
      "unsubscribe",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    let pong = client.call(
      "ping",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    assert_eq(pong, Json::null())

    // 未实现的方法返回 MethodNotFound (-32601)
    let unknown = expect_failure(
      client,
      "createTerminal",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    assert_eq(unknown.code, @rpc.method_not_found)
  })
}
