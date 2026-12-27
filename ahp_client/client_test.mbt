///|
/// 验证传输无关的 `AhpClient` SDK 可通过纯强类型 API 驱动完整对话并配合 `@ahp.reduce_chat` 还原本地状态镜像。
async test "AhpClient drives initialize, create_session, subscribe, start_turn, and local reducer mirror" {
  let host = @ahp_host.AhpHost::new_mock(
    default_directory="file:///workspace",
    mock_chunk_delay_ms=0,
  )
  let (c_frames, s_frames) = @rpc.memory_frames_pair()
  let client = @ahp_client.AhpClient::from_endpoint(
    @rpc.Endpoint::from_memory(c_frames, timeout_ms=Some(2000)),
    client_id="sdk-test-client",
  )
  let server_ep = @rpc.Endpoint::from_memory(s_frames, timeout_ms=Some(2000))
  let envelopes : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
    kind=Unbounded,
  )

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(server_ep) })
    group.spawn_bg(no_wait=true, async fn() {
      client.run(on_action=env => { let _ = envelopes.try_put(env) })
    })

    client.ping()
    let init_res = client.initialize()
    assert_eq(init_res.protocol_version, "1.2.0")
    assert_eq(init_res.snapshots.length(), 1)
    let root_state = @ahp.RootState::from_json(init_res.snapshots[0].state)
    assert_eq(root_state.agents.length(), 1)

    client.create_session("ahp-session:/sdk-1")
    let summaries = client.list_sessions()
    assert_eq(summaries.length(), 1)
    assert_eq(summaries[0].resource, "ahp-session:/sdk-1")

    let sess_snap = client.subscribe("ahp-session:/sdk-1")
    let sess_state = @ahp.SessionState::from_json(sess_snap.state)
    let chat_uri = sess_state.default_chat

    let chat_snap = client.subscribe(chat_uri)
    let mut local_chat = @ahp.ChatState::from_json(chat_snap.state)

    let seq = client.start_turn(chat_uri, "turn-sdk-1", "hello from sdk")
    assert_eq(seq, 1L)

    for ;; {
      let env = envelopes.get()
      if env.channel == chat_uri {
        local_chat = @ahp.reduce_chat(local_chat, env.action)
        if local_chat.turns.length() == 1 {
          break
        }
      }
    }

    // 验证客户端本地通过纯 Reducer 镜像出的 ChatState 与服务端重新拉取的快照完全相等
    let server_snap = client.subscribe(chat_uri)
    let server_chat = @ahp.ChatState::from_json(server_snap.state)
    assert_eq(local_chat.turns, server_chat.turns)
    assert_eq(local_chat.status, @ahp.status_idle)

    client.dispose_session("ahp-session:/sdk-1")
    assert_eq(client.list_sessions().length(), 0)

    c_frames.close()
    s_frames.close()
    group.return_immediately(())
  })
}
