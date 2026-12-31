///|
priv struct CliOptions {
  host : String
  port : Int
  ws_path : String
  auth_token : String
  allowed_origins : Array[String]
  allowed_dirs : Array[String]
  verbose : Bool
  quiet : Bool
  mock_mode : Bool
  acp_cmd : String
  acp_args : Array[String]
  acp_auth_method : String?
  provider : String
  display_name : String
  show_help : Bool
}

///|
fn print_usage() -> Unit {
  println("agy-ahp — ACP v1 to AHP 1.2.0 bridge for Google Antigravity")
  println("")
  println("Usage: agy-ahp [options]")
  println("  --host <addr>         Bind address (default: 127.0.0.1)")
  println("  --port <port>         Listen port (default: 18765)")
  println("  --path <path>         WebSocket path (default: /ahp)")
  println("  --allow-dir <path>    Allowed workspace root for resource* APIs (repeatable; default: cwd)")
  println("  --allow-origin <url>  Extra allowed WebSocket Origin (repeatable; default allows vscode-file://vscode-app)")
  println("  --acp-cmd <cmd>       ACP v1 executable (default: agy)")
  println("  --acp-arg <arg>       ACP v1 arg (repeatable; default: acp when --acp-cmd is default)")
  println("  --auth-method <id>    ACP authenticate methodId (default: first advertised)")
  println("  --provider <id>       AHP agent provider ID (default: antigravity)")
  println("  --name <name>         AHP agent display name (default: Antigravity)")
  println("  --mock                Run built-in streaming Mock Host instead of spawning ACP")
  println("  --verbose             Enable raw JSON-RPC wire-tap logs (off by default)")
  println("  --quiet               Disable lifecycle logs as well")
  println("  -h, --help            Show this help message")
}

///|
/// 解析并校验 TCP 端口号（0..=65535）。
fn parse_port(raw : String) -> Int? {
  if raw.length() == 0 {
    return None
  }
  let mut val = 0
  for ch in raw {
    if ch < '0' || ch > '9' {
      return None
    }
    val = val * 10 + (ch.to_int() - '0'.to_int())
    if val > 65535 {
      return None
    }
  }
  Some(val)
}

///|
fn require_next_arg(args : Array[String], i : Int, flag : String) -> String {
  if i + 1 >= args.length() {
    println("error: \{flag} requires a value")
    @env.exit(2)
  }
  args[i + 1]
}

///|
fn parse_cli_args(args : Array[String]) -> CliOptions {
  let mut host = "127.0.0.1"
  let mut port = @ahp_ws.default_port
  let mut ws_path = @ahp_ws.default_ws_path
  let allowed_origins : Array[String] = [@ahp_ws.default_vscode_origin]
  let allowed_dirs : Array[String] = []
  let mut verbose = false
  let mut quiet = false
  let mut mock_mode = false
  let mut acp_cmd = "agy"
  let mut custom_cmd = false
  let acp_args : Array[String] = []
  let mut acp_auth_method : String? = None
  let mut provider = "antigravity"
  let mut display_name = "Antigravity"
  let mut show_help = false

  let mut i = 1
  while i < args.length() {
    match args[i] {
      "-h" | "--help" => show_help = true
      "--verbose" => verbose = true
      "--quiet" => {
        quiet = true
        verbose = false
      }
      "--mock" => mock_mode = true
      "--host" => {
        host = require_next_arg(args, i, "--host")
        i += 1
      }
      "--port" => {
        let raw = require_next_arg(args, i, "--port")
        match parse_port(raw) {
          Some(parsed) => port = parsed
          None => {
            println("error: invalid port '\{raw}' (expected 0..65535)")
            @env.exit(2)
          }
        }
        i += 1
      }
      "--path" => {
        ws_path = require_next_arg(args, i, "--path")
        i += 1
      }
      "--allow-dir" => {
        allowed_dirs.push(require_next_arg(args, i, "--allow-dir"))
        i += 1
      }
      "--allow-origin" => {
        allowed_origins.push(require_next_arg(args, i, "--allow-origin"))
        i += 1
      }
      "--acp-cmd" => {
        acp_cmd = require_next_arg(args, i, "--acp-cmd")
        custom_cmd = true
        i += 1
      }
      "--acp-arg" => {
        acp_args.push(require_next_arg(args, i, "--acp-arg"))
        i += 1
      }
      "--auth-method" => {
        acp_auth_method = Some(require_next_arg(args, i, "--auth-method"))
        i += 1
      }
      "--provider" => {
        provider = require_next_arg(args, i, "--provider")
        i += 1
      }
      "--name" => {
        display_name = require_next_arg(args, i, "--name")
        i += 1
      }
      other => {
        println("error: unknown argument '\{other}'")
        print_usage()
        @env.exit(2)
      }
    }
    i += 1
  }

  // 规范化 WebSocket 路径，确保始终以 `/` 开头（避免出现 `ws://host:port?token=...` 缺少斜杠）
  if ws_path.length() == 0 {
    ws_path = "/"
  } else if !ws_path.has_prefix("/") {
    ws_path = "/\{ws_path}"
  }

  // 未自定义命令且未显式传参时，默认执行 `agy acp`
  if !custom_cmd && acp_args.length() == 0 {
    acp_args.push("acp")
  }

  // 每次启动自动生成密码学安全随机令牌（不接受命令行传参，避免经由进程参数或 shell 历史泄露）
  let auth_token = @ahp_ws.generate_auth_token()

  CliOptions::{
    host,
    port,
    ws_path,
    auth_token,
    allowed_origins,
    allowed_dirs,
    verbose,
    quiet,
    mock_mode,
    acp_cmd,
    acp_args,
    acp_auth_method,
    provider,
    display_name,
    show_help,
  }
}

///|
fn default_directory_uri() -> String? {
  match @env.current_dir() {
    Some(dir) => Some(@ahp_host.path_to_file_uri(dir))
    None => None
  }
}

///|
fn log_with_timestamp(line : String) -> Unit {
  let ts = @ahp.format_iso8601_utc(@env.now().reinterpret_as_int64())
  println("[\{ts}] \{line}")
}

///|
fn format_elapsed_tenths(elapsed_ms : Int64) -> String {
  let clamped = if elapsed_ms < 0L { 0L } else { elapsed_ms }
  let secs = clamped / 1000L
  let tenths = (clamped % 1000L) / 100L
  "\{secs}.\{tenths}s"
}

///|
async fn write_stderr(text : String) -> Unit {
  @stdio.stderr.write(text) catch {
    err => if @async.is_being_cancelled() { raise err }
  }
}

///|
/// 在启动认证期间以单行状态动画告知用户当前阶段（不显示误导性的百分比进度条）。
async fn run_status_spinner(
  started_ms : Int64,
  stage_ref : Ref[String],
) -> Unit {
  let frames : Array[String] = ["-", "\\", "|", "/"]
  let mut idx = 0
  let mut last_len = 0
  for ;; {
    let elapsed = format_elapsed_tenths(
      @env.now().reinterpret_as_int64() - started_ms,
    )
    let line = "[\{frames[idx % frames.length()]}] \{stage_ref.val} (\{elapsed})"
    let pad = if last_len > line.length() {
      " ".repeat(last_len - line.length())
    } else {
      ""
    }
    last_len = line.length()
    write_stderr("\r\{line}\{pad}")
    idx += 1
    @async.sleep(150)
  }
}

///|
fn format_startup_error(err : Error) -> String {
  match err {
    @bridge.AcpStartupError(msg) => msg
    other => "\{other}"
  }
}

///|
fn print_listening_banner(opts : CliOptions, actual_port : Int) -> Unit {
  let mode_label = if opts.mock_mode {
    "Mock Host"
  } else {
    "ACP bridge (\{opts.acp_cmd} \{opts.acp_args.join(" ")})"
  }
  let ws_url = @ahp_ws.append_token_to_url(
    "ws://\{opts.host}:\{actual_port}\{opts.ws_path}",
    opts.auth_token,
  )
  let vscode_addr = @ahp_ws.append_token_to_url(
    "\{opts.host}:\{actual_port}\{opts.ws_path}",
    opts.auth_token,
  )
  println("agy-ahp listening [\{mode_label}]:")
  println("  Health check : http://\{opts.host}:\{actual_port}/healthz")
  println("  AHP WebSocket: \{ws_url}")
  println("  VS Code addr : \{vscode_addr}")
  if opts.verbose {
    println("  Wire-tap log : enabled (raw JSON-RPC frames printed to stdout)")
  } else {
    println(
      "  Wire-tap log : off (pass --verbose to inspect raw JSON-RPC frames)",
    )
  }
}

///|
async fn main {
  let opts = parse_cli_args(@env.args())
  if opts.show_help {
    print_usage()
    return
  }

  let startup_active : Ref[Bool] = Ref(!opts.mock_mode)
  let startup_stderr : Array[String] = []
  let stage_ref : Ref[String] = Ref("Starting \{opts.acp_cmd}...")

  let on_log : ((String) -> Unit)? = if opts.quiet {
    None
  } else {
    Some(fn(line) {
      if startup_active.val {
        if line.has_prefix("[acp stderr]") && startup_stderr.length() < 12 {
          startup_stderr.push(line)
        }
        return
      }
      log_with_timestamp(line)
    })
  }
  let default_directory = default_directory_uri()
  let allowed_roots : Array[String]? = if opts.allowed_dirs.length() > 0 {
    let roots : Array[String] = opts.allowed_dirs.copy()
    if default_directory is Some(dir) {
      roots.push(dir)
    }
    Some(roots)
  } else {
    None
  }
  let host = if opts.mock_mode {
    @ahp_host.AhpHost::new_mock(default_directory?, allowed_roots?, on_log?)
  } else {
    @bridge.new_acp_host(
      command=opts.acp_cmd,
      args=opts.acp_args,
      provider=opts.provider,
      display_name=opts.display_name,
      auth_method?=opts.acp_auth_method,
      default_directory?,
      allowed_roots?,
      strict_startup=true,
      on_startup_stage=stage => stage_ref.val = stage,
      on_log?,
    )
  }

  let config = @ahp_ws.ServerConfig::{
    host: opts.host,
    port: opts.port,
    ws_path: opts.ws_path,
    auth_token: opts.auth_token,
    allowed_origins: opts.allowed_origins,
    wire_tap: opts.verbose,
    on_log,
  }

  if opts.mock_mode {
    let srv = @ahp_ws.AhpServer::bind(config, host)
    defer srv.close()
    print_listening_banner(opts, srv.port())
    srv.run()
    return
  }

  let started_ms = @env.now().reinterpret_as_int64()
  // 先完成 ACP 启动与认证门控，认证成功后再绑定并对外提供 AHP 服务；失败则直接退出
  host.with_background_group(auto_start=false, async fn() {
    @async.with_task_group(async fn(ui_group) {
      if !opts.quiet {
        ui_group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
          run_status_spinner(started_ms, stage_ref)
        })
      }
      host.start_background()
      ui_group.return_immediately(())
    })
    startup_active.val = false
    if !opts.quiet {
      let elapsed = format_elapsed_tenths(
        @env.now().reinterpret_as_int64() - started_ms,
      )
      write_stderr(
        "\r[ok] \{opts.acp_cmd} authenticated and ready (\{elapsed})                    \n",
      )
    }
    let srv = @ahp_ws.AhpServer::bind(config, host)
    defer srv.close()
    print_listening_banner(opts, srv.port())
    srv.run()
  }) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      let msg = format_startup_error(err)
      if startup_active.val {
        write_stderr(
          "\r[error] failed to start/authenticate \{opts.acp_cmd}: \{msg}                    \n",
        )
        for line in startup_stderr {
          write_stderr("  \{line}\n")
        }
      } else {
        write_stderr("[error] server failed: \{msg}\n")
      }
      @env.exit(1)
    }
  }
}
