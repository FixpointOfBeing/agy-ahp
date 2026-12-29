///|
/// 开箱即用的流式 Mock Host（本身也是对 `AhpHost::from_turn_handler` 自定义 Agent 接口的最小示范实现）。

///|
/// 创建一个无需外部进程即可流式回复的 Mock `AhpHost`（用于 `--mock` 离线演示与协议测试桩）。
pub fn AhpHost::new_mock(
  provider~ : String = "antigravity",
  display_name~ : String = "Antigravity (Mock)",
  description~ : String = "Google Antigravity ACP bridge (Mock host)",
  default_directory? : String,
  allowed_roots? : Array[String],
  server_version~ : String = "0.1.0",
  mock_chunk_delay_ms~ : Int = 40,
  on_log? : (String) -> Unit,
) -> AhpHost {
  let models = [
    @ahp.SessionModelInfo::{
      id: "mock-default",
      provider,
      name: "Antigravity Default (Mock)",
      max_context_window: Some(128_000L),
    },
  ]
  AhpHost::from_turn_handler(
    async fn(ctx, req) {
      let chunks : Array[String] = [
        "你好！这里是 **agy-ahp Mock Host**。\n\n",
        "我已收到你的消息：\n> ",
        req.text,
        "\n\n这是一条通过 AHP 协议流式推送的模拟回复（`chat/responsePart` → `chat/delta` → `chat/turnComplete`）。",
      ]
      for chunk in chunks {
        if mock_chunk_delay_ms > 0 {
          @async.sleep(mock_chunk_delay_ms)
        }
        if !ctx.is_active() {
          return
        }
        ctx.emit_markdown(chunk)
      }
      ctx.complete()
    },
    provider~,
    display_name~,
    description~,
    models~,
    default_directory?,
    allowed_roots?,
    server_version~,
    on_log?,
  )
}
