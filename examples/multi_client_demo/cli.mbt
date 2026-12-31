///|
priv struct DemoOptions {
  workspace : String?
  user_data_dir : String?
  windows : Int32
  port : Int32
  auth_token : String
  provider : String
  display_name : String
  acp_cmd : String
  acp_args : Array[String]
  acp_auth_method : String?
  mock_mode : Bool
  disable_skills : Bool
  code_cmd : String
  no_launch : Bool
  no_observer : Bool
  verbose : Bool
  show_help : Bool
}

///|
fn print_usage() -> Unit {
  let usage =
    #|multi_client_demo — Launch agy-ahp + VS Code Agents Windows + live MoonBit sync observer
    #|
    #|Usage: moon run examples/multi_client_demo -- [options] [workspace_dir]
    #|  [workspace_dir]       Target workspace folder (default: current directory)
    #|  --workspace <dir>     Target workspace folder (same as positional arg)
    #|  --user-data-dir <dir> Base prefix for isolated VS Code profile dirs (default: auto temp dirs)
    #|  --windows <count>     Number of VS Code Agents Windows to open (1..8, default: 2)
    #|  --port <port>         AHP listen port (default: 0 = auto free port)
    #|  --provider <id>       AHP agent provider ID (default: antigravity)
    #|  --name <name>         Agent display name in VS Code (default: Antigravity (agy-ahp))
    #|  --acp-cmd <cmd>       ACP v1 executable (default: agy)
    #|  --acp-arg <arg>       ACP v1 arg (repeatable; default: acp when --acp-cmd is default)
    #|  --auth-method <id>    ACP authenticate methodId (default: first advertised)
    #|  --mock                Use built-in streaming Mock Host (no agy required)
    #|  --enable-skills       Keep VS Code skill bundling enabled (disabled by default)
    #|  --code-cmd <cmd>      VS Code CLI binary (default: code / code.cmd)
    #|  --no-launch           Prepare profiles and run server without spawning VS Code
    #|  --no-observer         Disable the built-in MoonBit terminal sync observer
    #|  --verbose             Enable raw JSON-RPC wire-tap logs
    #|  -h, --help            Show this help message
  println(usage)
}

///|
fn parse_uint_range(raw : String, min_val : Int32, max_val : Int32) -> Int32? {
  if raw.length() == 0 {
    return None
  }
  let mut val = 0
  for ch in raw {
    if ch < '0' || ch > '9' {
      return None
    }
    val = val * 10 + (ch.to_int() - '0'.to_int())
    if val > max_val {
      return None
    }
  }
  if val < min_val {
    None
  } else {
    Some(val)
  }
}

///|
fn require_arg_value(
  args : Array[String],
  i : Int32,
  flag : String,
) -> String raise Failure {
  if i + 1 >= args.length() {
    fail("\{flag} requires a value")
  }
  args[i + 1]
}

///|
fn parse_demo_args(args : Array[String]) -> DemoOptions raise Failure {
  let mut workspace : String? = None
  let mut user_data_dir : String? = None
  let mut windows = 2
  let mut port = 0
  let mut provider = "antigravity"
  let mut display_name = "Antigravity (agy-ahp)"
  let mut acp_cmd = "agy"
  let mut custom_cmd = false
  let acp_args : Array[String] = []
  let mut acp_auth_method : String? = None
  let mut mock_mode = false
  let mut disable_skills = true
  let mut code_cmd = default_code_cmd()
  let mut no_launch = false
  let mut no_observer = false
  let mut verbose = false
  let mut show_help = false

  let mut i = 1
  while i < args.length() {
    match args[i] {
      "-h" | "--help" => show_help = true
      "--mock" => mock_mode = true
      "--enable-skills" => disable_skills = false
      "--no-launch" => no_launch = true
      "--no-observer" => no_observer = true
      "--verbose" => verbose = true
      "--workspace" => {
        workspace = Some(require_arg_value(args, i, "--workspace"))
        i += 1
      }
      "--user-data-dir" => {
        user_data_dir = Some(require_arg_value(args, i, "--user-data-dir"))
        i += 1
      }
      "--windows" => {
        let raw = require_arg_value(args, i, "--windows")
        match parse_uint_range(raw, 1, 8) {
          Some(parsed) => windows = parsed
          None => fail("invalid --windows count '\{raw}' (expected 1..8)")
        }
        i += 1
      }
      "--port" => {
        let raw = require_arg_value(args, i, "--port")
        match parse_uint_range(raw, 0, 65535) {
          Some(parsed) => port = parsed
          None => fail("invalid port '\{raw}' (expected 0..65535)")
        }
        i += 1
      }
      "--provider" => {
        provider = require_arg_value(args, i, "--provider")
        i += 1
      }
      "--name" => {
        display_name = require_arg_value(args, i, "--name")
        i += 1
      }
      "--acp-cmd" => {
        acp_cmd = require_arg_value(args, i, "--acp-cmd")
        custom_cmd = true
        i += 1
      }
      "--acp-arg" => {
        acp_args.push(require_arg_value(args, i, "--acp-arg"))
        i += 1
      }
      "--auth-method" => {
        acp_auth_method = Some(require_arg_value(args, i, "--auth-method"))
        i += 1
      }
      "--code-cmd" => {
        code_cmd = require_arg_value(args, i, "--code-cmd")
        i += 1
      }
      other =>
        if other.has_prefix("-") {
          fail("unknown argument '\{other}'")
        } else if workspace is None {
          workspace = Some(other)
        } else {
          fail("unexpected extra positional argument '\{other}'")
        }
    }
    i += 1
  }

  if !custom_cmd && acp_args.length() == 0 {
    acp_args.push("acp")
  }

  DemoOptions::{
    workspace,
    user_data_dir,
    windows,
    port,
    auth_token: @ahp_ws.generate_auth_token(),
    provider,
    display_name,
    acp_cmd,
    acp_args,
    acp_auth_method,
    mock_mode,
    disable_skills,
    code_cmd,
    no_launch,
    no_observer,
    verbose,
    show_help,
  }
}

///|
async fn resolve_workspace_dir(raw : String?) -> String {
  let candidate = match raw {
    Some(dir) => dir
    None => @env.current_dir().unwrap_or(".")
  }
  let canonical = @fs.realpath(candidate) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      fail("workspace path does not exist: \{candidate}")
    }
  }
  let kind = @fs.kind(canonical, follow_symlink=true) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      fail("cannot inspect workspace path: \{canonical}")
    }
  }
  if kind != @fs.FileKind::Directory {
    fail("workspace path is not a directory: \{canonical}")
  }
  canonical
}
