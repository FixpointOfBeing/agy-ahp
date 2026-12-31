///|
/// 最小自定义 MoonBit Agent Host 示例：
/// 启动后监听 `127.0.0.1:18766/ahp`，可直接配置到 VS Code `chat.remoteAgentHosts` 中体验思考过程、
/// 交互式工具权限审批与流式 Markdown 输出。
async fn main {
  let host = @ahp_host.AhpHost::from_turn_handler(
    provider="custom-moonbit-agent",
    display_name="Custom MoonBit Agent",
    description="Minimal example agent built with agy-ahp MoonBit SDK",
    async fn(ctx, req) {
      ctx.emit_reasoning("Checking whether we should run a sample tool...")
      let decision = ctx.request_tool_approval(
        "demo-tool-1",
        "echo",
        "Echo user prompt",
        [
          @ahp_host.PermissionChoice::{
            id: "allow",
            label: "Allow once",
            is_approve: true,
          },
          @ahp_host.PermissionChoice::{
            id: "deny",
            label: "Deny",
            is_approve: false,
          },
        ],
        tool_input="{\"text\":\"\{req.text}\"}",
      )
      match decision {
        Approved(_) => {
          ctx.complete_tool(
            "demo-tool-1",
            true,
            "Echoed prompt",
            output_text=req.text,
          )
          ctx.emit_markdown("Tool approved! Echoed: **\{req.text}**")
          ctx.emit_usage(input_tokens=16L, output_tokens=20L)
          ctx.complete()
        }
        Denied(_) => {
          ctx.emit_markdown("Tool execution was denied by the user.")
          ctx.complete()
        }
        Cancelled => ctx.cancel()
      }
    },
  )

  let config = @ahp_ws.ServerConfig::{
    ..@ahp_ws.ServerConfig::default(),
    port: 18766,
  }
  let server = @ahp_ws.AhpServer::bind(config, host)
  println("Custom MoonBit AHP Host listening on \{server.ws_url()}")
  println("VS Code address: \{server.vscode_address()}")
  println("Health check: http://127.0.0.1:18766/healthz")
  server.run()
}
