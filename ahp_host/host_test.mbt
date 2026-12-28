///|
/// 演示并验证第三方开发者如何仅用 `AhpHost::from_turn_handler` 编写自定义 MoonBit Agent（含思考、工具权限审批与流式回复），
/// 并通过 `@ahp_client.AhpClient` 完成全强类型端到端交互。
async test "Custom MoonBit Agent built with AhpHost::from_turn_handler pairs cleanly with AhpClient" {
  let host = @ahp_host.AhpHost::from_turn_handler(
    provider="my-moonbit-agent",
    display_name="My MoonBit Agent",
    async fn(ctx, req) {
      ctx.set_title("Custom: \{req.text}")
      ctx.emit_reasoning("Checking permission before running tool...")

      let decision = ctx.request_tool_approval(
        "tc-custom-1",
        "run_shell",
        "echo hello",
        [
          @ahp_host.PermissionChoice::{
            id: "allow",
            label: "Allow",
            is_approve: true,
          },
          @ahp_host.PermissionChoice::{
            id: "deny",
            label: "Deny",
            is_approve: false,
          },
        ],
        tool_input="{\"cmd\":\"echo hello\"}",
      )

      match decision {
        Approved(opt_id) => {
          let chosen = opt_id.unwrap_or("none")
          ctx.complete_tool(
            "tc-custom-1",
            true,
            "echo hello",
            output_text="hello (\{chosen})",
          )
          ctx.emit_markdown("Approved and executed for: ")
          ctx.emit_markdown(req.text)
          ctx.emit_usage(input_tokens=42L, output_tokens=15L)
          ctx.complete()
        }
        _ => ctx.fail("denied", "tool execution was not approved")
      }
    },
  )

  let (c_frames, s_frames) = @rpc.memory_frames_pair()
  let client = @ahp_client.AhpClient::from_endpoint(
    @rpc.Endpoint::from_memory(c_frames, timeout_ms=Some(2000)),
    client_id="custom-client",
  )
  let server_ep = @rpc.Endpoint::from_memory(s_frames, timeout_ms=Some(2000))
  let actions : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
    kind=Unbounded,
  )

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(server_ep) })
    group.spawn_bg(no_wait=true, async fn() {
      client.run(on_action=env => { let _ = actions.try_put(env) })
    })

    let init_res = client.initialize()
    let root = @ahp.RootState::from_json(init_res.snapshots[0].state)
    assert_eq(root.agents[0].provider, "my-moonbit-agent")

    client.create_session(
      "my-moonbit-agent:/s1",
      provider="my-moonbit-agent",
    )
    let sess = @ahp.SessionState::from_json(
      client.subscribe("my-moonbit-agent:/s1").state,
    )
    let chat_uri = sess.default_chat
    let mut chat_state = @ahp.ChatState::from_json(
      client.subscribe(chat_uri).state,
    )

    let _ = client.start_turn(chat_uri, "t-1", "ship SDK")

    let mut ready_seen = 0
    let mut saw_unknown_rejection = false
    for ;; {
      let env = actions.get()
      if env.channel == chat_uri {
        if env.rejection_reason is Some(reason) &&
          reason.contains("unknown selectedOptionId") {
          saw_unknown_rejection = true
          // 非法选项被拒后，pending 审批仍保持有效，再次发送合法选项即可通过
          let _ = client.confirm_tool_call(
            chat_uri,
            "t-1",
            "tc-custom-1",
            true,
            selected_option_id="allow",
          )
          continue
        }
        chat_state = @ahp.reduce_chat(chat_state, env.action)
        if env.action is Object(act) &&
          act.get("type") is Some(String(kind)) {
          if kind == "chat/toolCallReady" {
            ready_seen += 1
            assert_eq(chat_state.status, @ahp.status_input_needed)
            // 先故意发一个不在 pending.choices 里的 selectedOptionId，验证服务端拒绝
            let _ = client.confirm_tool_call(
              chat_uri,
              "t-1",
              "tc-custom-1",
              true,
              selected_option_id="invalid-option-id",
            )
          } else if kind == "chat/turnComplete" {
            break
          }
        }
      }
    }

    assert_true(saw_unknown_rejection)
    assert_eq(ready_seen, 1)
    assert_eq(chat_state.status, @ahp.status_idle)
    assert_eq(chat_state.turns.length(), 1)
    assert_eq(chat_state.turns[0].response_parts.length(), 3)
    assert_eq(
      chat_state.turns[0].response_parts[2],
      @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{
        id: "part-2",
        content: "Approved and executed for: ship SDK",
      }),
    )

    c_frames.close()
    s_frames.close()
    group.return_immediately(())
  })
}

///|
async test "request_tool_approval times out cleanly to Cancelled when client does not respond" {
  let outcomes : Array[@ahp_host.ApprovalOutcome] = []
  let host = @ahp_host.AhpHost::from_turn_handler(
    provider="timeout-agent",
    display_name="Timeout Agent",
    async fn(ctx, _req) {
      let outcome = ctx.request_tool_approval(
        "tc-timeout",
        "run_shell",
        "sleep 10",
        [
          @ahp_host.PermissionChoice::{
            id: "allow",
            label: "Allow",
            is_approve: true,
          },
        ],
        timeout_ms=50,
      )
      outcomes.push(outcome)
      ctx.cancel()
    },
  )

  let (c_frames, s_frames) = @rpc.memory_frames_pair()
  let client = @ahp_client.AhpClient::from_endpoint(
    @rpc.Endpoint::from_memory(c_frames, timeout_ms=Some(2000)),
    client_id="timeout-client",
  )
  let server_ep = @rpc.Endpoint::from_memory(s_frames, timeout_ms=Some(2000))
  let actions : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
    kind=Unbounded,
  )

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { host.serve_connection(server_ep) })
    group.spawn_bg(no_wait=true, async fn() {
      client.run(on_action=env => { let _ = actions.try_put(env) })
    })

    let _ = client.initialize()
    client.create_session("timeout-agent:/s1", provider="timeout-agent")
    let sess = @ahp.SessionState::from_json(
      client.subscribe("timeout-agent:/s1").state,
    )
    let chat_uri = sess.default_chat
    let _ = client.subscribe(chat_uri)
    let _ = client.start_turn(chat_uri, "t-timeout", "trigger approval")

    // 客户端故意不回复 confirm_tool_call，验证 50ms 后自动超时取消
    for ;; {
      let env = actions.get()
      if env.channel == chat_uri &&
        env.action is Object(act) &&
        act.get("type") == Some(Json::string("chat/turnCancelled")) {
        break
      }
    }

    assert_eq(outcomes, [@ahp_host.ApprovalOutcome::Cancelled])
    c_frames.close()
    s_frames.close()
    group.return_immediately(())
  })
}

///|
test "encode_base64 matches RFC 4648 standard test vectors" {
  assert_eq(@ahp_host.encode_base64(b""), "")
  assert_eq(@ahp_host.encode_base64(b"f"), "Zg==")
  assert_eq(@ahp_host.encode_base64(b"fo"), "Zm8=")
  assert_eq(@ahp_host.encode_base64(b"foo"), "Zm9v")
  assert_eq(@ahp_host.encode_base64(b"foob"), "Zm9vYg==")
  assert_eq(@ahp_host.encode_base64(b"fooba"), "Zm9vYmE=")
  assert_eq(@ahp_host.encode_base64(b"foobar"), "Zm9vYmFy")
}

///|
test "percent_decode_path and require_file_uri_path handle spaces and UTF-8 URIs" {
  assert_eq(
    @ahp_host.require_file_uri_path("file:///home/user/my%20repo?x=1#top"),
    "/home/user/my repo",
  )
  assert_eq(
    @ahp_host.require_file_uri_path("file://localhost/tmp/test"),
    "/tmp/test",
  )
  assert_eq(
    @ahp_host.require_file_uri_path(
      "vscode-agent-host://127.0.0.1%3A18765/home/a%20b?_ah=xyz",
    ),
    "/home/a b",
  )
  assert_eq(
    @ahp_host.require_file_uri_path(
      "file:///tmp/%E4%B8%AD%E6%96%87%E6%96%87%E4%BB%B6.txt",
    ),
    "/tmp/中文文件.txt",
  )
  assert_eq(
    @ahp_host.require_file_uri_path("file:///tmp/%F0%9F%9A%80/demo%201.md"),
    "/tmp/🚀/demo 1.md",
  )
  // Windows 盘符 URI 与路径互转
  assert_eq(
    @ahp_host.require_file_uri_path("file:///C:/Users/Alice/my%20repo"),
    "C:/Users/Alice/my repo",
  )
  assert_eq(
    @ahp_host.require_file_uri_path(
      "vscode-agent-host://127.0.0.1%3A18765/C:/Users/Alice?_ah=1",
    ),
    "C:/Users/Alice",
  )
  assert_eq(
    @ahp_host.path_to_file_uri("C:\\Users\\Alice\\repo"),
    "file:///C:/Users/Alice/repo",
  )
  assert_eq(
    @ahp_host.path_to_file_uri("/home/alice/repo"),
    "file:///home/alice/repo",
  )
  // 目录前缀安全边界：兄弟目录 /home/alice-evil 绝不能匹配 /home/alice
  assert_true(@ahp_host.is_path_within_root("/home/alice", "/home/alice"))
  assert_true(
    @ahp_host.is_path_within_root("/home/alice/sub/a.txt", "/home/alice"),
  )
  assert_false(
    @ahp_host.is_path_within_root("/home/alice-evil/key", "/home/alice"),
  )
  assert_true(
    @ahp_host.is_path_within_root("C:\\Users\\Alice\\a.txt", "C:/Users/Alice"),
  )
  assert_false(
    @ahp_host.is_path_within_root("C:/Users/Alice2/a.txt", "C:/Users/Alice"),
  )
}
