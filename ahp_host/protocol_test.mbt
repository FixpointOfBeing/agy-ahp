///|
/// 在内存通道上启动一个 Mock `AhpHost`，供单元测试直接调用 AHP 方法。
async fn with_mock_host(test_body : async (@rpc.Endpoint) -> Unit) -> Unit {
  let cwd_uri = @ahp_host.path_to_file_uri(@env.current_dir().unwrap_or("."))
  let host = @ahp_host.AhpHost::new_mock(default_directory=cwd_uri)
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
  versions~ : Array[String] = ["1.2.0", "1.1.0", "1.0.0", "0.9.0"],
  initial_subscriptions~ : Array[String] = ["ahp-root://"],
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
    let expected_dir = @ahp_host.path_to_file_uri(
      @env.current_dir().unwrap_or("."),
    )
    assert_eq(obj.get("defaultDirectory"), Some(Json::string(expected_dir)))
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

    // subscribe 携带 flowControl 提议时，按 AHP 规范回退普通投递：返回 snapshot 且不含 flowControl
    let windowed = client.call(
      "subscribe",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "flowControl": Json::object({
          "receive": Json::object({
            "windowBytes": Json::number(1048576.0),
            "maxFrameBytes": Json::number(16777216.0),
          }),
        }),
      }),
    )
    guard windowed is Object(w_obj) else { abort("expected subscribe object") }
    assert_true(w_obj.get("snapshot") is Some(Object(_)))
    assert_eq(w_obj.get("flowControl"), None)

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

///|
/// 在内存通道上启动 Mock `AhpHost`，并把服务端推送的每条通知写入 `notices` 队列供断言。
async fn with_mock_host_and_notices(
  mock_chunk_delay_ms~ : Int32 = 0,
  test_body : async (@rpc.Endpoint, @aqueue.Queue[(String, Json?)]) -> Unit,
) -> Unit {
  let host = @ahp_host.AhpHost::new_mock(
    default_directory="file:///workspace",
    mock_chunk_delay_ms~,
  )
  let (client_frames, server_frames) = @rpc.memory_frames_pair()
  let client = @rpc.Endpoint::from_memory(client_frames, timeout_ms=Some(2000))
  let server = @rpc.Endpoint::from_memory(server_frames, timeout_ms=Some(2000))
  let notices : @aqueue.Queue[(String, Json?)] = @aqueue.Queue(kind=Unbounded)

  @async.with_task_group(async fn(group) {
    group.spawn_bg(async fn() { host.serve_connection(server) })
    group.spawn_bg(async fn() {
      client.run(on_notify=(meth, params) => {
        let _ = notices.try_put((meth, params))
      })
    })
    defer {
      client_frames.close()
      server_frames.close()
    }
    test_body(client, notices)
  })
}

///|
fn extract_action_type(params : Json?) -> String? {
  match params {
    Some(Object(obj)) =>
      match obj.get("action") {
        Some(Object(action)) =>
          match action.get("type") {
            Some(String(t)) => Some(t)
            _ => None
          }
        _ => None
      }
    _ => None
  }
}

///|
async test "createSession, listSessions, subscribe, and disposeSession lifecycle" {
  with_mock_host_and_notices(async fn(client, notices) {
    let _ = do_initialize(client)

    // 未知 provider 返回 ProviderNotFound (-32002)
    let bad_provider = expect_failure(
      client,
      "createSession",
      params=Json::object({
        "channel": Json::string("ahp-session:/s-bad"),
        "provider": Json::string("no-such-agent"),
      }),
    )
    assert_eq(bad_provider.code, @rpc.provider_not_found)

    // 创建会话成功
    let created = client.call(
      "createSession",
      params=Json::object({
        "channel": Json::string("ahp-session:/s1"),
        "provider": Json::string("antigravity"),
      }),
    )
    assert_eq(created, Json::null())

    // 重复创建返回 SessionAlreadyExists (-32003)
    let dup = expect_failure(
      client,
      "createSession",
      params=Json::object({
        "channel": Json::string("ahp-session:/s1"),
        "provider": Json::string("antigravity"),
      }),
    )
    assert_eq(dup.code, @rpc.session_already_exists)

    // 根频道收到 activeSessionsChanged 与 root/sessionAdded 通知
    let (m1, p1) = notices.get()
    assert_eq(m1, "action")
    assert_eq(extract_action_type(p1), Some("root/activeSessionsChanged"))
    let (m2, _) = notices.get()
    assert_eq(m2, "root/sessionAdded")

    // listSessions 返回新建会话
    let listed = client.call(
      "listSessions",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    guard listed is Object(list_obj) &&
      list_obj.get("items") is Some(Array(items)) else {
      abort("expected items array")
    }
    assert_eq(items.length(), 1)

    // 订阅 session 频道，拿到默认 chat URI
    let sub_session = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/s1") }),
    )
    guard sub_session is Object(sub_obj) &&
      sub_obj.get("snapshot") is Some(Object(snap_obj)) &&
      snap_obj.get("state") is Some(Object(state_obj)) &&
      state_obj.get("defaultChat") is Some(String(chat_uri)) else {
      abort("expected session snapshot with defaultChat")
    }
    assert_true(chat_uri.has_prefix("ahp-chat:"))

    // 销毁会话并验证 listSessions 变空
    let disposed = client.call(
      "disposeSession",
      params=Json::object({ "channel": Json::string("ahp-session:/s1") }),
    )
    assert_eq(disposed, Json::null())
    let after = client.call(
      "listSessions",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    assert_eq(after, Json::object({ "items": Json::array([]) }))
  })
}

///|
async test "dispatchAction(chat/turnStarted) streams mock reply to completion" {
  with_mock_host_and_notices(mock_chunk_delay_ms=0, async fn(client, notices) {
    let _ = do_initialize(client, initial_subscriptions=[])
    let _ = client.call(
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-session:/s-chat") }),
    )
    let sub_session = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/s-chat") }),
    )
    guard sub_session is Object(sub_obj) &&
      sub_obj.get("snapshot") is Some(Object(snap_obj)) &&
      snap_obj.get("state") is Some(Object(state_obj)) &&
      state_obj.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }

    // 仅订阅 chat 频道，便于精确验证该频道的 action 序列
    client.notify(
      "unsubscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/s-chat") }),
    )
    let _ = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )

    // 发送用户消息启动 Turn
    client.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(1.0),
        "action": Json::object({
          "type": Json::string("chat/turnStarted"),
          "turnId": Json::string("turn-1"),
          "startedAt": Json::string("2026-12-27T13:00:00.000Z"),
          "message": Json::object({
            "text": Json::string("你好 MoonBit"),
            "origin": Json::object({ "kind": Json::string("user") }),
          }),
        }),
      }),
    )

    // 收集 action 通知直到 chat/turnComplete
    let seen_types : Array[String] = []
    let assembled = StringBuilder()
    for ;; {
      let (meth, params) = notices.get()
      assert_eq(meth, "action")
      guard extract_action_type(params) is Some(t) else {
        abort("missing action.type")
      }
      seen_types.push(t)
      if t == "chat/delta" {
        if params is Some(Object(env_obj)) &&
          env_obj.get("action") is Some(Object(act_obj)) &&
          act_obj.get("content") is Some(String(chunk)) {
          assembled.write_string(chunk)
        }
      }
      if t == "chat/turnComplete" {
        break
      }
    }

    assert_eq(seen_types[0], "chat/turnStarted")
    assert_eq(seen_types[1], "chat/responsePart")
    assert_true(seen_types.contains("chat/delta"))
    assert_eq(seen_types[seen_types.length() - 1], "chat/turnComplete")
    assert_true(assembled.to_string().contains("你好 MoonBit"))

    // 再次 subscribe chat 快照，验证已完成 Turn 已持久化在内存状态中
    let final_sub = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )
    guard final_sub is Object(fs_obj) &&
      fs_obj.get("snapshot") is Some(Object(fs_snap)) &&
      fs_snap.get("state") is Some(Object(chat_state)) &&
      chat_state.get("turns") is Some(Array(turns)) else {
      abort("expected final chat snapshot with turns")
    }
    assert_eq(turns.length(), 1)
    assert_eq(chat_state.get("activeTurn"), None)
  })
}

///|
async test "chat/turnCancelled stops an in-flight mock streaming turn" {
  with_mock_host_and_notices(mock_chunk_delay_ms=30, async fn(client, notices) {
    let _ = do_initialize(client, initial_subscriptions=[])
    let _ = client.call(
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-session:/s-cancel") }),
    )
    let sub_session = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/s-cancel") }),
    )
    guard sub_session is Object(sub_obj) &&
      sub_obj.get("snapshot") is Some(Object(snap_obj)) &&
      snap_obj.get("state") is Some(Object(state_obj)) &&
      state_obj.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }
    client.notify(
      "unsubscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/s-cancel") }),
    )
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
          "turnId": Json::string("turn-cancel"),
          "startedAt": Json::string("2026-12-27T13:00:00.000Z"),
          "message": Json::object({
            "text": Json::string("cancel me"),
            "origin": Json::object({ "kind": Json::string("user") }),
          }),
        }),
      }),
    )

    // 收到 chat/turnStarted 后立即取消
    let (_, first) = notices.get()
    assert_eq(extract_action_type(first), Some("chat/turnStarted"))
    client.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(2.0),
        "action": Json::object({
          "type": Json::string("chat/turnCancelled"),
          "turnId": Json::string("turn-cancel"),
          "duration": Json::number(5.0),
        }),
      }),
    )

    let mut saw_cancelled = false
    for ;; {
      let (_, p) = notices.get()
      if extract_action_type(p) == Some("chat/turnCancelled") {
        saw_cancelled = true
        break
      }
    }
    assert_true(saw_cancelled)

    // 快照中该 Turn 状态应为 cancelled 且不再有 activeTurn
    let snap = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )
    guard snap is Object(s_obj) &&
      s_obj.get("snapshot") is Some(Object(snap_o)) &&
      snap_o.get("state") is Some(Object(st)) &&
      st.get("turns") is Some(Array(turns)) &&
      turns.length() == 1 &&
      turns[0] is Object(turn_obj) else {
      abort("expected 1 cancelled turn")
    }
    assert_eq(turn_obj.get("state"), Some(Json::string("cancelled")))
  })
}

///|
async test "reconnect restores surviving subscriptions in snapshot mode" {
  with_mock_host(async fn(client) {
    let res = client.call(
      "reconnect",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "clientId": Json::string("reconnecting-client"),
        "lastSeenServerSeq": Json::number(0.0),
        "subscriptions": Json::array([
          Json::string("ahp-root://"),
          Json::string("ahp-session:/gone"),
        ]),
      }),
    )
    guard res is Object(obj) && obj.get("snapshots") is Some(Array(snaps)) else {
      abort("expected snapshot reconnect result")
    }
    assert_eq(obj.get("type"), Some(Json::string("snapshot")))
    assert_eq(snaps.length(), 1)
  })
}

///|
async test "resourceResolve and resourceList inspect local directories and reject missing paths" {
  with_mock_host(async fn(client) {
    let _ = do_initialize(client, initial_subscriptions=[])
    let cwd = @env.current_dir().unwrap_or(".")
    let cwd_uri = @ahp_host.path_to_file_uri(cwd)
    let norm_cwd = cwd.replace_all(old="\\", new="/")
    let wrapped_path = if norm_cwd.has_prefix("/") {
      norm_cwd
    } else {
      "/\{norm_cwd}"
    }

    // 当前工作目录在 Linux / macOS / Windows 上一定存在且为 directory
    let resolved = client.call(
      "resourceResolve",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "uri": Json::string(cwd_uri),
      }),
    )
    guard resolved is Object(res_obj) else {
      abort("expected resourceResolve object")
    }
    assert_eq(res_obj.get("type"), Some(Json::string("directory")))

    // 兼容 VS Code 远程包装 URI：vscode-agent-host://<authority>/...
    let wrapped = client.call(
      "resourceResolve",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "uri": Json::string(
          "vscode-agent-host://127.0.0.1%3A18765\{wrapped_path}?_ah=abc",
        ),
      }),
    )
    guard wrapped is Object(w_obj) else {
      abort("expected wrapped resourceResolve object")
    }
    assert_eq(w_obj.get("type"), Some(Json::string("directory")))

    // resourceList 返回 entries 数组
    let listed = client.call(
      "resourceList",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "uri": Json::string(cwd_uri),
      }),
    )
    guard listed is Object(list_obj) else {
      abort("expected resourceList object")
    }
    assert_true(list_obj.get("entries") is Some(Array(_)))

    // 越出 allowed_roots 的父目录必须被拒绝（PermissionDenied -32009），防止越权遍历/读宿主机敏感文件
    let parent_escape = expect_failure(
      client,
      "resourceList",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "uri": Json::string("\{cwd_uri}/.."),
      }),
    )
    assert_eq(parent_escape.code, @rpc.permission_denied)

    // 不存在的路径返回 NotFound (-32008)
    let missing = expect_failure(
      client,
      "resourceResolve",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "uri": Json::string("file:///definitely-does-not-exist-agy-ahp"),
      }),
    )
    assert_eq(missing.code, @rpc.not_found)
  })
}

///|
async test "createSession accepts provider-scheme session URIs and rejects reserved schemes" {
  with_mock_host(async fn(client) {
    let _ = do_initialize(client, initial_subscriptions=[])

    // VS Code 某些版本会传 <provider>:/<uuid>（如 antigravity:/...）作为会话 URI
    let ok = client.call(
      "createSession",
      params=Json::object({
        "channel": Json::string("antigravity:/sess-provider-uri"),
        "provider": Json::string("antigravity"),
      }),
    )
    assert_eq(ok, Json::null())

    // 保留频道方案（ahp-chat: / ahp-root://）应被拒绝
    let bad = expect_failure(
      client,
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-chat:/not-a-session") }),
    )
    assert_eq(bad.code, @rpc.invalid_params)
  })
}

///|
async test "resourceRead reads UTF-8 and Base64 files and rejects directories or bad encoding" {
  with_mock_host(async fn(client) {
    let _ = do_initialize(client, initial_subscriptions=[])
    let cwd = @env.current_dir().unwrap_or(".")
    let cwd_uri = @ahp_host.path_to_file_uri(cwd)
    let mod_uri = @ahp_host.path_to_file_uri("\{cwd}/moon.mod")

    // 读取仓库内的 moon.mod（UTF-8）
    let utf8 = client.call(
      "resourceRead",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "uri": Json::string(mod_uri),
        "encoding": Json::string("utf-8"),
      }),
    )
    guard utf8 is Object(u_obj) && u_obj.get("data") is Some(String(text)) else {
      abort("expected utf-8 resourceRead result")
    }
    assert_eq(u_obj.get("encoding"), Some(Json::string("utf-8")))
    assert_true(text.contains("agy-ahp"))

    // 同一文件以 base64 读取
    let b64 = client.call(
      "resourceRead",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "uri": Json::string(mod_uri),
        "encoding": Json::string("base64"),
      }),
    )
    guard b64 is Object(b_obj) && b_obj.get("data") is Some(String(encoded)) else {
      abort("expected base64 resourceRead result")
    }
    assert_eq(b_obj.get("encoding"), Some(Json::string("base64")))
    assert_true(encoded.length() > 0)

    // 目录与不存在的文件均返回 NotFound (-32008)
    let dir_err = expect_failure(
      client,
      "resourceRead",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "uri": Json::string(cwd_uri),
      }),
    )
    assert_eq(dir_err.code, @rpc.not_found)

    let missing = expect_failure(
      client,
      "resourceRead",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "uri": Json::string("file:///definitely-missing-agy-ahp.txt"),
      }),
    )
    assert_eq(missing.code, @rpc.not_found)

    // 越出 allowed_roots 的路径在 resourceRead 上同样被拒绝（PermissionDenied -32009）
    let outside_read = expect_failure(
      client,
      "resourceRead",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "uri": Json::string("\{cwd_uri}/.."),
      }),
    )
    assert_eq(outside_read.code, @rpc.permission_denied)

    // 非法 encoding 返回 InvalidParams (-32602)
    let bad_enc = expect_failure(
      client,
      "resourceRead",
      params=Json::object({
        "channel": Json::string("ahp-root://"),
        "uri": Json::string(mod_uri),
        "encoding": Json::string("latin1"),
      }),
    )
    assert_eq(bad_enc.code, @rpc.invalid_params)
  })
}

///|
async test "two subscribed clients both receive broadcast actions for the same chat" {
  let host = @ahp_host.AhpHost::new_mock(
    default_directory="file:///workspace",
    mock_chunk_delay_ms=0,
  )
  let (c1_frames, s1_frames) = @rpc.memory_frames_pair()
  let (c2_frames, s2_frames) = @rpc.memory_frames_pair()
  let c1 = @rpc.Endpoint::from_memory(c1_frames, timeout_ms=Some(2000))
  let s1 = @rpc.Endpoint::from_memory(s1_frames, timeout_ms=Some(2000))
  let c2 = @rpc.Endpoint::from_memory(c2_frames, timeout_ms=Some(2000))
  let s2 = @rpc.Endpoint::from_memory(s2_frames, timeout_ms=Some(2000))
  let c2_notices : @aqueue.Queue[(String, Json?)] = @aqueue.Queue(
    kind=Unbounded,
  )

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(s1) })
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(s2) })
    group.spawn_bg(no_wait=true, async fn() { c1.run() })
    group.spawn_bg(no_wait=true, async fn() {
      c2.run(on_notify=(meth, params) => {
        let _ = c2_notices.try_put((meth, params))
      })
    })

    let _ = do_initialize(c1, initial_subscriptions=[])
    let _ = do_initialize(c2, initial_subscriptions=[])
    let _ = c1.call(
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-session:/shared") }),
    )
    let sub_s = c1.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/shared") }),
    )
    guard sub_s is Object(so) &&
      so.get("snapshot") is Some(Object(sn)) &&
      sn.get("state") is Some(Object(st)) &&
      st.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }
    let _ = c1.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )
    let _ = c2.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )

    // c1 发起对话，验证旁观客户端 c2 收到完整的 turnStarted → delta → turnComplete 广播
    c1.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(1.0),
        "action": Json::object({
          "type": Json::string("chat/turnStarted"),
          "turnId": Json::string("shared-turn-1"),
          "startedAt": Json::string("2026-12-27T16:00:00.000Z"),
          "message": Json::object({
            "text": Json::string("sync check"),
            "origin": Json::object({ "kind": Json::string("user") }),
          }),
        }),
      }),
    )

    let mut saw_start = false
    let mut saw_delta = false
    let mut saw_done = false
    for ;; {
      let (meth, params) = c2_notices.get()
      if meth == "action" {
        match extract_action_type(params) {
          Some("chat/turnStarted") => saw_start = true
          Some("chat/delta") => saw_delta = true
          Some("chat/turnComplete") => {
            saw_done = true
            break
          }
          _ => ()
        }
      }
    }
    assert_true(saw_start && saw_delta && saw_done)

    c1_frames.close()
    s1_frames.close()
    c2_frames.close()
    s2_frames.close()
    group.return_immediately(())
  })
}

///|
async test "second chat/turnStarted while turn is active returns rejectionReason" {
  with_mock_host_and_notices(mock_chunk_delay_ms=40, async fn(client, notices) {
    let _ = do_initialize(client, initial_subscriptions=[])
    let _ = client.call(
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-session:/busy") }),
    )
    let sub_s = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/busy") }),
    )
    guard sub_s is Object(so) &&
      so.get("snapshot") is Some(Object(sn)) &&
      sn.get("state") is Some(Object(st)) &&
      st.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }
    client.notify(
      "unsubscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/busy") }),
    )
    let _ = client.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )

    let make_start = fn(tid : String, seq : Double) {
      Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(seq),
        "action": Json::object({
          "type": Json::string("chat/turnStarted"),
          "turnId": Json::string(tid),
          "startedAt": Json::string("2026-12-27T16:00:00.000Z"),
          "message": Json::object({
            "text": Json::string("hello"),
            "origin": Json::object({ "kind": Json::string("user") }),
          }),
        }),
      })
    }
    client.notify("dispatchAction", params=make_start("t-first", 1.0))
    client.notify("dispatchAction", params=make_start("t-second", 2.0))

    let mut saw_rejection = false
    for ;; {
      let (_, params) = notices.get()
      if params is Some(Object(env_o)) &&
        env_o.get("rejectionReason") is Some(String(reason)) {
        assert_true(reason.contains("already active"))
        saw_rejection = true
        break
      }
    }
    assert_true(saw_rejection)
  })
}

///|
async fn do_vscode_initialize(
  client : @rpc.Endpoint,
  client_id : String,
  initial_subscriptions~ : Array[String] = ["ahp-root://"],
) -> Json {
  client.call(
    "initialize",
    params=Json::object({
      "channel": Json::string("ahp-root://"),
      "clientId": Json::string(client_id),
      "clientInfo": Json::object({
        "name": Json::string("vscode-agents-window"),
      }),
      "protocolVersions": Json::array([Json::string("1.2.0")]),
      "initialSubscriptions": Json::array(
        initial_subscriptions.map(s => Json::string(s)),
      ),
    }),
  )
}

///|
async test "VS Code eager draft sessions stay isolated until first turn and resist unintentional disposeSession" {
  let host = @ahp_host.AhpHost::new_mock(
    default_directory="file:///workspace",
    mock_chunk_delay_ms=0,
  )
  let (c1_frames, s1_frames) = @rpc.memory_frames_pair()
  let (c2_frames, s2_frames) = @rpc.memory_frames_pair()
  let c1 = @rpc.Endpoint::from_memory(c1_frames, timeout_ms=Some(2000))
  let s1 = @rpc.Endpoint::from_memory(s1_frames, timeout_ms=Some(2000))
  let c2 = @rpc.Endpoint::from_memory(c2_frames, timeout_ms=Some(2000))
  let s2 = @rpc.Endpoint::from_memory(s2_frames, timeout_ms=Some(2000))
  let c2_notices : @aqueue.Queue[(String, Json?)] = @aqueue.Queue(
    kind=Unbounded,
  )

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(s1) })
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(s2) })
    group.spawn_bg(no_wait=true, async fn() { c1.run() })
    group.spawn_bg(no_wait=true, async fn() {
      c2.run(on_notify=(meth, params) => {
        let _ = c2_notices.try_put((meth, params))
      })
    })

    let _ = do_vscode_initialize(c1, "vscode-w1")
    let _ = do_vscode_initialize(c2, "vscode-w2")

    // w1 创建并丢弃空草稿：w2 看不到草稿也不应收到任何通知
    let _ = c1.call(
      "createSession",
      params=Json::object({
        "channel": Json::string("ahp-session:/draft-discard"),
      }),
    )
    let w2_list_empty = c2.call(
      "listSessions",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    assert_eq(w2_list_empty, Json::object({ "items": Json::array([]) }))

    let _ = c1.call(
      "disposeSession",
      params=Json::object({
        "channel": Json::string("ahp-session:/draft-discard"),
      }),
    )

    // w1 创建第二个草稿：发送首条消息前 w2 列表仍为空
    let _ = c1.call(
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-session:/draft-used") }),
    )
    let w2_still_empty = c2.call(
      "listSessions",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    assert_eq(w2_still_empty, Json::object({ "items": Json::array([]) }))

    let sub_s = c1.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/draft-used") }),
    )
    guard sub_s is Object(so) &&
      so.get("snapshot") is Some(Object(sn)) &&
      sn.get("state") is Some(Object(st)) &&
      st.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }

    // 首条消息物化会话，w2 立即收到 root/sessionAdded 并能在 listSessions 中看到
    c1.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(1.0),
        "action": @ahp.action_chat_turn_started(
          "draft-t1", "2026-12-31T10:00:00.000Z", "hello synced world",
        ),
      }),
    )

    let mut saw_added_for_used = false
    for ;; {
      let (meth, params) = c2_notices.get()
      if meth == "root/sessionAdded" {
        guard params is Some(Object(p)) &&
          p.get("summary") is Some(Object(sum)) &&
          sum.get("resource") is Some(String(res)) else {
          abort("expected summary.resource")
        }
        assert_eq(res, "ahp-session:/draft-used")
        assert_eq(sum.get("title"), Some(Json::string("hello synced world")))
        saw_added_for_used = true
        break
      }
    }
    assert_true(saw_added_for_used)

    let w2_listed = c2.call(
      "listSessions",
      params=Json::object({ "channel": Json::string("ahp-root://") }),
    )
    guard w2_listed is Object(lo) && lo.get("items") is Some(Array(items)) else {
      abort("expected items")
    }
    assert_eq(items.length(), 1)

    // 已物化会话拒绝 VS Code 误触发的 disposeSession（w1 和 w2 均拒绝）
    let err_w1 = expect_failure(
      c1,
      "disposeSession",
      params=Json::object({ "channel": Json::string("ahp-session:/draft-used") }),
    )
    assert_eq(err_w1.code, -32600)
    let err_w2 = expect_failure(
      c2,
      "disposeSession",
      params=Json::object({ "channel": Json::string("ahp-session:/draft-used") }),
    )
    assert_eq(err_w2.code, -32600)

    c1_frames.close()
    s1_frames.close()
    c2_frames.close()
    s2_frames.close()
    group.return_immediately(())
  })
}

///|
async test "multi-client sync supports activeClientSet upsert, chat/truncated, and chat-channel title rename" {
  let host = @ahp_host.AhpHost::new_mock(
    default_directory="file:///workspace",
    mock_chunk_delay_ms=0,
  )
  let (c1_frames, s1_frames) = @rpc.memory_frames_pair()
  let (c2_frames, s2_frames) = @rpc.memory_frames_pair()
  let c1 = @rpc.Endpoint::from_memory(c1_frames, timeout_ms=Some(2000))
  let s1 = @rpc.Endpoint::from_memory(s1_frames, timeout_ms=Some(2000))
  let c2 = @rpc.Endpoint::from_memory(c2_frames, timeout_ms=Some(2000))
  let s2 = @rpc.Endpoint::from_memory(s2_frames, timeout_ms=Some(2000))
  let c2_notices : @aqueue.Queue[(String, Json?)] = @aqueue.Queue(
    kind=Unbounded,
  )

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(s1) })
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(s2) })
    group.spawn_bg(no_wait=true, async fn() { c1.run() })
    group.spawn_bg(no_wait=true, async fn() {
      c2.run(on_notify=(meth, params) => {
        let _ = c2_notices.try_put((meth, params))
      })
    })

    let _ = do_vscode_initialize(c1, "w1", initial_subscriptions=[])
    let _ = do_vscode_initialize(c2, "w2", initial_subscriptions=[])
    let _ = c1.call(
      "createSession",
      params=Json::object({ "channel": Json::string("ahp-session:/collab") }),
    )
    let sub_s = c1.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/collab") }),
    )
    guard sub_s is Object(so) &&
      so.get("snapshot") is Some(Object(sn)) &&
      sn.get("state") is Some(Object(st)) &&
      st.get("defaultChat") is Some(String(chat_uri)) else {
      abort("missing defaultChat")
    }
    let _ = c2.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/collab") }),
    )
    let _ = c1.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )
    let _ = c2.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )

    // 两个窗口同时上报 activeClientSet，快照中应同时保留 w1 与 w2
    c1.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string("ahp-session:/collab"),
        "clientSeq": Json::number(1.0),
        "action": @ahp.action_session_active_client_set(
          Json::object({ "clientId": Json::string("w1") }),
        ),
      }),
    )
    c2.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string("ahp-session:/collab"),
        "clientSeq": Json::number(1.0),
        "action": @ahp.action_session_active_client_set(
          Json::object({ "clientId": Json::string("w2") }),
        ),
      }),
    )
    let mut active_count = 0
    for ;; {
      let (meth, params) = c2_notices.get()
      if meth == "action" &&
        extract_action_type(params) == Some("session/activeClientSet") {
        active_count += 1
        if active_count == 2 {
          break
        }
      }
    }
    let sess_snap = c1.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/collab") }),
    )
    guard sess_snap is Object(ss_obj) &&
      ss_obj.get("snapshot") is Some(Object(ss_sn)) &&
      ss_sn.get("state") is Some(Object(ss_st)) &&
      ss_st.get("activeClients") is Some(Array(acs)) else {
      abort("expected activeClients array")
    }
    assert_eq(acs.length(), 2)

    // 在 chat 频道发送 session/titleChanged，应同步更新 session 与 chat 标题
    c2.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(2.0),
        "action": @ahp.action_session_title_changed("Renamed via chat"),
      }),
    )
    for ;; {
      let (meth, params) = c2_notices.get()
      if meth == "action" &&
        extract_action_type(params) == Some("session/titleChanged") {
        break
      }
    }
    let renamed_sess = c1.call(
      "subscribe",
      params=Json::object({ "channel": Json::string("ahp-session:/collab") }),
    )
    guard renamed_sess is Object(rs_o) &&
      rs_o.get("snapshot") is Some(Object(rs_sn)) &&
      rs_sn.get("state") is Some(Object(rs_st)) else {
      abort("expected session state")
    }
    assert_eq(rs_st.get("title"), Some(Json::string("Renamed via chat")))

    // 连续完成 2 轮对话后，由 w2 发起 chat/truncated 保留 turn-1 并重发 turn-2-new
    c1.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(2.0),
        "action": @ahp.action_chat_turn_started(
          "turn-1", "2026-12-31T10:01:00.000Z", "first",
        ),
      }),
    )
    for ;; {
      let (meth, params) = c2_notices.get()
      if meth == "action" &&
        extract_action_type(params) == Some("chat/turnComplete") {
        break
      }
    }
    c1.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(3.0),
        "action": @ahp.action_chat_turn_started(
          "turn-2", "2026-12-31T10:02:00.000Z", "second",
        ),
      }),
    )
    for ;; {
      let (meth, params) = c2_notices.get()
      if meth == "action" &&
        extract_action_type(params) == Some("chat/turnComplete") {
        break
      }
    }

    c2.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(3.0),
        "action": @ahp.action_chat_truncated(turn_id="turn-1"),
      }),
    )
    for ;; {
      let (meth, params) = c2_notices.get()
      if meth == "action" &&
        extract_action_type(params) == Some("chat/truncated") {
        break
      }
    }
    c2.notify(
      "dispatchAction",
      params=Json::object({
        "channel": Json::string(chat_uri),
        "clientSeq": Json::number(4.0),
        "action": @ahp.action_chat_turn_started(
          "turn-2-new", "2026-12-31T10:03:00.000Z", "second replacement",
        ),
      }),
    )
    for ;; {
      let (meth, params) = c2_notices.get()
      if meth == "action" &&
        extract_action_type(params) == Some("chat/turnComplete") {
        break
      }
    }

    let final_snap = c1.call(
      "subscribe",
      params=Json::object({ "channel": Json::string(chat_uri) }),
    )
    guard final_snap is Object(fs_o) &&
      fs_o.get("snapshot") is Some(Object(fs_sn)) &&
      fs_sn.get("state") is Some(Object(fs_st)) &&
      fs_st.get("turns") is Some(Array(turns)) &&
      turns.length() == 2 &&
      turns[0] is Object(t0) &&
      turns[1] is Object(t1) else {
      abort("expected 2 turns after truncate and replay")
    }
    assert_eq(t0.get("id"), Some(Json::string("turn-1")))
    assert_eq(t1.get("id"), Some(Json::string("turn-2-new")))

    c1_frames.close()
    s1_frames.close()
    c2_frames.close()
    s2_frames.close()
    group.return_immediately(())
  })
}
