///|
priv struct CliOptions {
  host : String
  port : Int
  ws_path : String
  auth_token : String?
  verbose : Bool
  show_help : Bool
}

///|
fn print_usage() -> Unit {
  println("agy-ahp — Agent Host Protocol (AHP 1.2.0) server (M2 Mock Host)")
  println("")
  println("Usage: agy-ahp [options]")
  println("  --host <addr>    Bind address (default: 127.0.0.1)")
  println("  --port <port>    Listen port (default: 8766)")
  println("  --path <path>    WebSocket path (default: /ahp)")
  println("  --token <token>  Optional Bearer / ?token= auth token")
  println("  --quiet          Disable raw JSON-RPC wire-tap logs")
  println("  -h, --help       Show this help message")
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
fn parse_cli_args(args : Array[String]) -> CliOptions {
  let mut host = "127.0.0.1"
  let mut port = 8766
  let mut ws_path = "/ahp"
  let mut auth_token : String? = None
  let mut verbose = true
  let mut show_help = false

  let mut i = 1
  while i < args.length() {
    match args[i] {
      "-h" | "--help" => show_help = true
      "--quiet" => verbose = false
      "--host" => {
        if i + 1 >= args.length() {
          println("error: --host requires a value")
          @env.exit(2)
        }
        host = args[i + 1]
        i += 1
      }
      "--port" => {
        if i + 1 >= args.length() {
          println("error: --port requires a value")
          @env.exit(2)
        }
        match parse_port(args[i + 1]) {
          Some(parsed) => port = parsed
          None => {
            println("error: invalid port '\{args[i + 1]}' (expected 0..65535)")
            @env.exit(2)
          }
        }
        i += 1
      }
      "--path" => {
        if i + 1 >= args.length() {
          println("error: --path requires a value")
          @env.exit(2)
        }
        ws_path = args[i + 1]
        i += 1
      }
      "--token" => {
        if i + 1 >= args.length() {
          println("error: --token requires a value")
          @env.exit(2)
        }
        auth_token = Some(args[i + 1])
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

  CliOptions::{ host, port, ws_path, auth_token, verbose, show_help }
}

///|
fn default_directory_uri() -> String? {
  match @env.current_dir() {
    Some(dir) => Some("file://\{dir}")
    None => None
  }
}

///|
fn log_with_timestamp(line : String) -> Unit {
  let ts = @ahp.format_iso8601_utc(@env.now().reinterpret_as_int64())
  println("[\{ts}] \{line}")
}

///|
async fn main {
  let opts = parse_cli_args(@env.args())
  if opts.show_help {
    print_usage()
    return
  }

  let default_directory = default_directory_uri()
  let host = match default_directory {
    Some(dir) => @bridge.AhpHost::new_mock(default_directory=dir)
    None => @bridge.AhpHost::new_mock()
  }
  let on_log : ((String) -> Unit)? = if opts.verbose {
    Some(log_with_timestamp)
  } else {
    None
  }
  let config = @server.ServerConfig::{
    host: opts.host,
    port: opts.port,
    ws_path: opts.ws_path,
    auth_token: opts.auth_token,
    on_log,
  }

  let srv = @server.AhpServer::bind(config, host)
  let actual_port = srv.port()
  println("agy-ahp M2 Mock Host listening:")
  println("  Health check : http://\{opts.host}:\{actual_port}/healthz")
  println("  AHP WebSocket: ws://\{opts.host}:\{actual_port}\{opts.ws_path}")
  println("  VS Code addr : \{opts.host}:\{actual_port}\{opts.ws_path}")
  if opts.verbose {
    println("  Wire-tap log : enabled (use --quiet to hide raw JSON-RPC frames)")
  }
  srv.run()
}
