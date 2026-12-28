///|
/// 最小端到端示例：在回环 WebSocket 上同时启动自定义 `AhpHost` 与 `AhpClient`，
/// 完成握手协商、创建会话、流式接收思考与正文分片，并输出纯 Reducer 归并后的最终对话结果。
async fn main {
  let host = @ahp_host.AhpHost::from_turn_handler(
    provider="demo-agent",
    display_name="Demo MoonBit Agent",
    async fn(ctx, req) {
      ctx.emit_reasoning("Analyzing prompt: \{req.text}")
      ctx.emit_markdown("Hello from **agy-ahp** MoonBit SDK! ")
      ctx.emit_markdown("You asked: `\{req.text}`.")
      ctx.emit_usage(input_tokens=10L, output_tokens=14L)
      ctx.complete()
    },
  )

  let config = @ahp_ws.ServerConfig::{
    ..@ahp_ws.ServerConfig::default(),
    port: 0,
  }
  let server = @ahp_ws.AhpServer::bind(config, host)
  defer server.close()
  let port = server.port()
  let url = "ws://127.0.0.1:\{port}/ahp"

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { server.run() })

    let actions : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
      kind=Unbounded,
    )
    @ahp_ws.with_ws_client(
      url,
      client_id="examples-client-demo",
      on_action=env => { let _ = actions.try_put(env) },
      async fn(client) {
        let init = client.initialize()
        println(
          "Connected: \{init.server_info.name} (AHP \{init.protocol_version})",
        )

        client.create_session("demo-agent:/s1", provider="demo-agent")
        let sess = @ahp.SessionState::from_json(
          client.subscribe("demo-agent:/s1").state,
        )
        let chat_uri = sess.default_chat
        let mut chat = @ahp.ChatState::from_json(
          client.subscribe(chat_uri).state,
        )

        let _ = client.start_turn(chat_uri, "turn-1", "Hello AHP 1.2.0")
        for ;; {
          let env = actions.get()
          if env.channel == chat_uri {
            chat = @ahp.reduce_chat(chat, env.action)
            if chat.turns.length() == 1 {
              break
            }
          }
        }

        for part in chat.turns[0].response_parts {
          match part {
            Reasoning(r) => println("[Reasoning] \{r.content}")
            Markdown(m) => println("[Markdown]  \{m.content}")
            ToolCall(t) => println("[ToolCall]  \{t.tool_name}")
            Error(e) => println("[Error]     \{e.stringify()}")
          }
        }
      },
    )
    group.return_immediately(())
  })
}
