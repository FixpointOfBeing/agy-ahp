///|
/// `ahp_ws` 客户端与服务端 WebSocket 传输层端到端测试。

///|
async fn with_ephemeral_ws_server(
  host : @ahp_host.AhpHost,
  auth_token? : String,
  allowed_origins~ : Array[String] = [],
  wire_tap~ : Bool = false,
  on_log? : (String) -> Unit,
  body : async (Int32, String, String) -> Unit,
) -> Unit {
  let config = @ahp_ws.ServerConfig::{
    host: "127.0.0.1",
    port: 0,
    ws_path: "/ahp",
    auth_token: auth_token.unwrap_or(""),
    allowed_origins,
    wire_tap,
    on_log,
  }
  let srv = @ahp_ws.AhpServer::bind(config, host)
  defer srv.close()
  let port = srv.port()
  let token = srv.auth_token()
  let ws_url = srv.ws_url()
  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { srv.run() })
    body(port, token, ws_url)
    group.return_immediately(())
  })
}

///|
test "generate_auth_token produces distinct 32-char URL-safe tokens and append_token_to_url appends query" {
  let t1 = @ahp_ws.generate_auth_token()
  let t2 = @ahp_ws.generate_auth_token()
  assert_eq(t1.length(), 32)
  assert_eq(t2.length(), 32)
  assert_true(t1 != t2)
  assert_eq(
    @ahp_ws.append_token_to_url("ws://127.0.0.1:18765/ahp", "abc"),
    "ws://127.0.0.1:18765/ahp?token=abc",
  )
  assert_eq(
    @ahp_ws.append_token_to_url("ws://127.0.0.1:18765/ahp?foo=1", "abc"),
    "ws://127.0.0.1:18765/ahp?foo=1&token=abc",
  )
}

///|
test "ServerConfig::default uses port 18765, auto-generates token, and allows VS Code desktop origin" {
  let cfg = @ahp_ws.ServerConfig::default()
  assert_eq(cfg.port, 18765)
  assert_eq(cfg.ws_path, "/ahp")
  assert_eq(cfg.auth_token.length(), 32)
  assert_eq(cfg.allowed_origins, [@ahp_ws.default_vscode_origin])
}

///|
async test "GET /healthz returns 200 ok JSON and unknown paths return 404" {
  let host = @ahp_host.AhpHost::new_mock(mock_chunk_delay_ms=0)
  with_ephemeral_ws_server(host, async fn(port, token, ws_url) {
    assert_eq(token.length(), 32)
    assert_eq(ws_url, "ws://127.0.0.1:\{port}/ahp?token=\{token}")
    let (res, body) = @http.get("http://127.0.0.1:\{port}/healthz")
    assert_eq(res.code, 200)
    assert_eq(
      @json.parse(body.text()),
      Json::object({ "ok": Json::boolean(true), "serverSeq": Json::number(0.0) }),
    )
    let (missing, _) = @http.get("http://127.0.0.1:\{port}/unknown")
    assert_eq(missing.code, 404)

    // 即使未显式传 token，也自动生成令牌并拒绝无令牌连接
    let rejected : Bool = try {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/ahp")
      ws.close()
      false
    } catch {
      @websocket.HandshakeRejected(_, resp) => resp.code == 401
      _ => false
    }
    assert_true(rejected)

    // 使用带自动生成令牌的 ws_url 可直接连接成功
    @ahp_ws.with_ws_client(ws_url, async fn(client) { client.ping() })
  })
}

///|
async test "with_ws_client authenticates and streams custom AhpHost turn over loopback WebSocket" {
  let host = @ahp_host.AhpHost::from_turn_handler(
    provider="echo-ws",
    display_name="Echo WS Agent",
    async fn(ctx, req) {
      ctx.emit_markdown("WS echo: \{req.text}")
      ctx.complete()
    },
  )
  let logs : Array[String] = []

  with_ephemeral_ws_server(
    host,
    auth_token="ws-secret",
    on_log=line => logs.push(line),
    async fn(port, _token, _ws_url) {
      // 未携带令牌时握手被 401 拒绝
      let rejected : Bool = try {
        let ws = @websocket.connect("ws://127.0.0.1:\{port}/ahp")
        ws.close()
        false
      } catch {
        @websocket.HandshakeRejected(_, resp) => resp.code == 401
        _ => false
      }
      assert_true(rejected)

      // 错误的 `?tkn=` 令牌被 401 拒绝
      let bad_tkn_rejected : Bool = try {
        let ws = @websocket.connect("ws://127.0.0.1:\{port}/ahp?tkn=wrong")
        ws.close()
        false
      } catch {
        @websocket.HandshakeRejected(_, resp) => resp.code == 401
        _ => false
      }
      assert_true(bad_tkn_rejected)

      // VS Code 使用的 `?tkn=` 查询参数可正常通过鉴权
      let ws_tkn = @websocket.connect(
        "ws://127.0.0.1:\{port}/ahp?tkn=ws-secret",
      )
      defer ws_tkn.close()
      let ep_tkn = @ahp_ws.endpoint_from_websocket(
        ws_tkn,
        timeout_ms=Some(2000),
      )
      let client_tkn = @ahp_client.AhpClient::from_endpoint(ep_tkn)
      @async.with_task_group(async fn(group) {
        group.spawn_bg(no_wait=true, async fn() { client_tkn.run() })
        client_tkn.ping()
        ws_tkn.send_close() catch {
          _ => ()
        }
        group.return_immediately(())
      })

      // 使用 with_ws_client 自动附带 Bearer 令牌并流式完成一轮对话
      let actions : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
        kind=Unbounded,
      )
      @ahp_ws.with_ws_client(
        "ws://127.0.0.1:\{port}/ahp",
        auth_token="ws-secret",
        on_action=env => {
          let _ = actions.try_put(env)
        },
        async fn(client) {
          let init = client.initialize()
          assert_eq(init.protocol_version, "1.2.0")

          client.create_session("echo-ws:/s1", provider="echo-ws")
          let sess = @ahp.SessionState::from_json(
            client.subscribe("echo-ws:/s1").state,
          )
          let chat_uri = sess.default_chat
          let mut chat = @ahp.ChatState::from_json(
            client.subscribe(chat_uri).state,
          )

          let _ = client.start_turn(chat_uri, "t-ws-1", "hello sdk")
          for ;; {
            let env = actions.get()
            if env.channel == chat_uri {
              chat = @ahp.reduce_chat(chat, env.action)
              if chat.turns.length() == 1 {
                break
              }
            }
          }
          assert_eq(chat.turns[0].response_parts, [
            @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{
              id: "part-1",
              content: "WS echo: hello sdk",
            }),
          ])
        },
      )
    },
  )

  assert_true(logs.iter().any(l => l.contains("[ws#1] connected")))
  // 默认关闭 wire_tap，不应把原始 JSON-RPC 帧打入日志
  assert_false(logs.iter().any(l => l.contains("[ws#1 <-]")))
}

///|
async test "WebSocket /ahp rejects untrusted browser Origin with 403 and allows VS Code and whitelisted Origins" {
  let host = @ahp_host.AhpHost::new_mock(mock_chunk_delay_ms=0)
  let logs : Array[String] = []
  with_ephemeral_ws_server(
    host,
    allowed_origins=[@ahp_ws.default_vscode_origin, "https://trusted.local"],
    on_log=line => logs.push(line),
    async fn(port, _token, ws_url) {
      // 未在白名单的网页 Origin 必须被 403 拒绝（防御 CSWSH）并记录日志
      let evil_rejected : Bool = try {
        let ws = @websocket.connect(ws_url, headers={
          "origin": "https://evil.example.com",
        })
        ws.close()
        false
      } catch {
        @websocket.HandshakeRejected(_, resp) => resp.code == 403
        _ => false
      }
      assert_true(evil_rejected)

      // VS Code Agents Window（Electron 渲染进程）默认 Origin 正常通过
      let ws_vscode = @websocket.connect(ws_url, headers={
        "origin": @ahp_ws.default_vscode_origin,
      })
      defer ws_vscode.close()
      let ep_vscode = @ahp_ws.endpoint_from_websocket(
        ws_vscode,
        timeout_ms=Some(2000),
      )
      let client_vscode = @ahp_client.AhpClient::from_endpoint(ep_vscode)
      @async.with_task_group(async fn(group) {
        group.spawn_bg(no_wait=true, async fn() { client_vscode.run() })
        client_vscode.ping()
        ws_vscode.send_close() catch {
          _ => ()
        }
        group.return_immediately(())
      })

      // 显式白名单内的 Origin 正常通过
      let ws_ok = @websocket.connect(ws_url, headers={
        "origin": "https://trusted.local",
      })
      defer ws_ok.close()
      let ep = @ahp_ws.endpoint_from_websocket(ws_ok, timeout_ms=Some(2000))
      let client = @ahp_client.AhpClient::from_endpoint(ep)
      @async.with_task_group(async fn(group) {
        group.spawn_bg(no_wait=true, async fn() { client.run() })
        client.ping()
        ws_ok.send_close() catch {
          _ => ()
        }
        group.return_immediately(())
      })
      let _ = port
    },
  )
  assert_true(
    logs
    .iter()
    .any(l => {
      l.contains("rejected 403 forbidden origin: https://evil.example.com")
    }),
  )
}

///|
async test "two WebSocket clients stay synchronized on the same session and chat" {
  let host = @ahp_host.AhpHost::from_turn_handler(
    provider="sync-ws",
    display_name="Sync WS Agent",
    async fn(ctx, req) {
      ctx.emit_markdown("Synced: \{req.text}")
      ctx.complete()
    },
  )

  with_ephemeral_ws_server(host, async fn(_port, _token, ws_url) {
    let actions_a : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
      kind=Unbounded,
    )
    let actions_b : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
      kind=Unbounded,
    )

    @ahp_ws.with_ws_client(
      ws_url,
      client_id="ws-client-a",
      on_action=env => {
        let _ = actions_a.try_put(env)
      },
      async fn(client_a) {
        @ahp_ws.with_ws_client(
          ws_url,
          client_id="ws-client-b",
          on_action=env => {
            let _ = actions_b.try_put(env)
          },
          async fn(client_b) {
            let _ = client_a.initialize()
            let _ = client_b.initialize()

            client_a.create_session("sync-ws:/shared-ws", provider="sync-ws")
            let sess_a = @ahp.SessionState::from_json(
              client_a.subscribe("sync-ws:/shared-ws").state,
            )
            let chat_uri = sess_a.default_chat
            let mut chat_a = @ahp.ChatState::from_json(
              client_a.subscribe(chat_uri).state,
            )
            let mut chat_b = @ahp.ChatState::from_json(
              client_b.subscribe(chat_uri).state,
            )

            // 客户端 A 发起对话，验证客户端 A 和客户端 B 通过 WebSocket 广播归并出完全一致的状态
            let _ = client_a.start_turn(chat_uri, "ws-sync-t1", "multi window")
            for ;; {
              let env = actions_a.get()
              if env.channel == chat_uri {
                chat_a = @ahp.reduce_chat(chat_a, env.action)
                if chat_a.turns.length() == 1 {
                  break
                }
              }
            }
            for ;; {
              let env = actions_b.get()
              if env.channel == chat_uri {
                chat_b = @ahp.reduce_chat(chat_b, env.action)
                if chat_b.turns.length() == 1 {
                  break
                }
              }
            }
            assert_eq(chat_a.turns, chat_b.turns)
            assert_eq(chat_b.turns[0].response_parts, [
              @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{
                id: "part-1",
                content: "Synced: multi window",
              }),
            ])
          },
        )
      },
    )
  })
}

///|
async test "two WebSocket clients synchronize cross-window tool confirmation without selectedOptionId and truncation" {
  let host = @ahp_host.AhpHost::from_turn_handler(
    provider="approval-ws",
    display_name="Approval WS Agent",
    async fn(ctx, req) {
      if req.turn_id == "t-approve" {
        let decision = ctx.request_tool_approval(
          "tc-1",
          "read_file",
          "Read README.md",
          [
            @ahp_host.PermissionChoice::{
              id: "allow_once",
              label: "Allow",
              is_approve: true,
            },
            @ahp_host.PermissionChoice::{
              id: "deny_once",
              label: "Deny",
              is_approve: false,
            },
          ],
        )
        let label = match decision {
          Approved(Some(id)) => "approved:\{id}"
          Approved(None) => "approved:none"
          Denied(Some(id)) => "denied:\{id}"
          Denied(None) => "denied:none"
          Cancelled => "cancelled"
        }
        ctx.complete_tool("tc-1", true, "Read README.md", output_text=label)
        ctx.emit_markdown("Result: \{label}")
      } else {
        ctx.emit_markdown("Follow-up: \{req.text}")
      }
      ctx.complete()
    },
  )

  with_ephemeral_ws_server(host, async fn(_port, _token, ws_url) {
    let actions_a : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
      kind=Unbounded,
    )
    let actions_b : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
      kind=Unbounded,
    )

    @ahp_ws.with_ws_client(
      ws_url,
      client_id="ws-approve-a",
      on_action=env => {
        let _ = actions_a.try_put(env)
      },
      async fn(client_a) {
        @ahp_ws.with_ws_client(
          ws_url,
          client_id="ws-approve-b",
          on_action=env => {
            let _ = actions_b.try_put(env)
          },
          async fn(client_b) {
            let _ = client_a.initialize()
            let _ = client_b.initialize()

            client_a.create_session(
              "approval-ws:/shared",
              provider="approval-ws",
            )
            let sess_a = @ahp.SessionState::from_json(
              client_a.subscribe("approval-ws:/shared").state,
            )
            let chat_uri = sess_a.default_chat
            let mut chat_a = @ahp.ChatState::from_json(
              client_a.subscribe(chat_uri).state,
            )
            let mut chat_b = @ahp.ChatState::from_json(
              client_b.subscribe(chat_uri).state,
            )

            // 窗口 A 发起 Turn 1，窗口 B 在未传 selectedOptionId 的情况下点击 Allow
            let _ = client_a.start_turn(chat_uri, "t-approve", "read readme")
            let mut b_confirmed = false
            for ;; {
              let env = actions_b.get()
              if env.channel == chat_uri {
                chat_b = @ahp.reduce_chat(chat_b, env.action)
                if env.action is Object(act) &&
                  act.get("type") == Some(Json::string("chat/toolCallReady")) &&
                  !b_confirmed {
                  b_confirmed = true
                  let _ = client_b.confirm_tool_call(
                    chat_uri, "t-approve", "tc-1", true,
                  )
                }
                if chat_b.turns.length() == 1 {
                  break
                }
              }
            }
            for ;; {
              let env = actions_a.get()
              if env.channel == chat_uri {
                chat_a = @ahp.reduce_chat(chat_a, env.action)
                if chat_a.turns.length() == 1 {
                  break
                }
              }
            }

            assert_true(b_confirmed)
            assert_eq(chat_a.turns, chat_b.turns)
            guard chat_b.turns[0].response_parts[0]
              is @ahp.ResponsePart::ToolCall(tc) else {
              abort("expected ToolCall part")
            }
            assert_eq(tc.status, "completed")
            assert_eq(tc.success, Some(true))
            assert_eq(
              chat_b.turns[0].response_parts[1],
              @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{
                id: "part-1",
                content: "Result: approved:allow_once",
              }),
            )

            // 窗口 B 截断历史后发起后续轮次，双端应再次收敛到一致状态
            let _ = client_b.dispatch(chat_uri, @ahp.action_chat_truncated())
            for ;; {
              let env = actions_b.get()
              if env.channel == chat_uri {
                chat_b = @ahp.reduce_chat(chat_b, env.action)
                if env.action is Object(act) &&
                  act.get("type") == Some(Json::string("chat/truncated")) {
                  break
                }
              }
            }
            for ;; {
              let env = actions_a.get()
              if env.channel == chat_uri {
                chat_a = @ahp.reduce_chat(chat_a, env.action)
                if env.action is Object(act) &&
                  act.get("type") == Some(Json::string("chat/truncated")) {
                  break
                }
              }
            }
            assert_eq(chat_a.turns.length(), 0)
            assert_eq(chat_b.turns.length(), 0)

            let _ = client_b.start_turn(chat_uri, "t-follow", "after reset")
            for ;; {
              let env = actions_a.get()
              if env.channel == chat_uri {
                chat_a = @ahp.reduce_chat(chat_a, env.action)
                if chat_a.turns.length() == 1 {
                  break
                }
              }
            }
            for ;; {
              let env = actions_b.get()
              if env.channel == chat_uri {
                chat_b = @ahp.reduce_chat(chat_b, env.action)
                if chat_b.turns.length() == 1 {
                  break
                }
              }
            }
            assert_eq(chat_a.turns, chat_b.turns)
            assert_eq(
              chat_a.turns[0].response_parts[0],
              @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{
                id: "part-2",
                content: "Follow-up: after reset",
              }),
            )
          },
        )
      },
    )
  })
}
