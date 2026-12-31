///|
/// 一键启动示例：在进程内启动 `agy-ahp`（支持真实 `agy acp`、`--mock` 或自定义 ACP Agent），
/// 生成带隔离 `--user-data-dir` 的 VS Code 配置（默认关闭 `chat.useAgentSkills` 以避免首次建会话扫描本地 skills 卡顿），
/// 并自动拉起 VS Code Agents Window 连接到指定工作区。

///|
priv struct LaunchOptions {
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
  verbose : Bool
  show_help : Bool
}

///|
#cfg(platform="windows")
fn default_code_cmd() -> String {
  "code.cmd"
}

///|
#cfg(not(platform="windows"))
fn default_code_cmd() -> String {
  "code"
}

///|
#cfg(platform="windows")
fn path_sep() -> String {
  "\\"
}

///|
#cfg(not(platform="windows"))
fn path_sep() -> String {
  "/"
}

///|
fn join_path(base : String, child : String) -> String {
  let sep = path_sep()
  if base.has_suffix("/") || base.has_suffix("\\") {
    "\{base}\{child}"
  } else {
    "\{base}\{sep}\{child}"
  }
}

///|
fn print_usage() -> Unit {
  println(
    "vscode_launch — Start agy-ahp and open VS Code Agents Window on a workspace",
  )
  println("")
  println("Usage: moon run examples/vscode_launch -- [options] [workspace_dir]")
  println(
    "  [workspace_dir]       Target workspace folder (default: current directory)",
  )
  println(
    "  --workspace <dir>     Target workspace folder (same as positional arg)",
  )
  println(
    "  --user-data-dir <dir> Isolated VS Code profile dir (default: auto temp dir)",
  )
  println(
    "  --windows <count>     Number of isolated VS Code windows to launch (1..8, default: 1)",
  )
  println(
    "  --port <port>         AHP listen port (default: 0 = auto free port)",
  )
  println(
    "  --provider <id>       AHP agent provider ID (default: antigravity)",
  )
  println(
    "  --name <name>         Agent display name in VS Code (default: Antigravity (agy-ahp))",
  )
  println("  --acp-cmd <cmd>       ACP v1 executable (default: agy)")
  println(
    "  --acp-arg <arg>       ACP v1 arg (repeatable; default: acp when --acp-cmd is default)",
  )
  println(
    "  --auth-method <id>    ACP authenticate methodId (default: first advertised)",
  )
  println(
    "  --mock                Use built-in streaming Mock Host (no agy required)",
  )
  println(
    "  --enable-skills       Keep VS Code skill bundling enabled (disabled by default to avoid 30-90s stall)",
  )
  println(
    "  --code-cmd <cmd>      VS Code CLI binary (default: code / code.cmd)",
  )
  println(
    "  --no-launch           Start agy-ahp and write settings.json without spawning VS Code",
  )
  println("  --verbose             Enable raw JSON-RPC wire-tap logs")
  println("  -h, --help            Show this help message")
}

///|
fn parse_port(raw : String) -> Int32? {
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
fn parse_launch_args(args : Array[String]) -> LaunchOptions raise Failure {
  let mut workspace : String? = None
  let mut user_data_dir : String? = None
  let mut windows = 1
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
  let mut verbose = false
  let mut show_help = false

  let mut i = 1
  while i < args.length() {
    match args[i] {
      "-h" | "--help" => show_help = true
      "--mock" => mock_mode = true
      "--enable-skills" => disable_skills = false
      "--no-launch" => no_launch = true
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
        match parse_port(raw) {
          Some(parsed) if parsed >= 1 && parsed <= 8 => windows = parsed
          _ => fail("invalid --windows count '\{raw}' (expected 1..8)")
        }
        i += 1
      }
      "--port" => {
        let raw = require_arg_value(args, i, "--port")
        match parse_port(raw) {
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

  let auth_token = @ahp_ws.generate_auth_token()

  LaunchOptions::{
    workspace,
    user_data_dir,
    windows,
    port,
    auth_token,
    provider,
    display_name,
    acp_cmd,
    acp_args,
    acp_auth_method,
    mock_mode,
    disable_skills,
    code_cmd,
    no_launch,
    verbose,
    show_help,
  }
}

///|
/// 生成写入隔离 profile `User/settings.json` 的配置对象。
///
/// 为什么默认同时写入 `"chat.useAgentSkills": false` 与 `"chat.agentSkillsLocations"`：
/// 在 VS Code 1.150+ 中，仅设置 `chat.useAgentSkills: false` 只会阻止 `findAgentSkills()` 与 `/` 补全，
/// Customizations 模块仍会按 `chat.agentSkillsLocations` 默认值去扫描 `$HOME` 下的
/// `~/.copilot/skills`、`~/.agents/skills`、`~/.claude/skills`（即使指定了独立 `--user-data-dir`）。
/// 将三者一并显式设为 `false` 才能彻底跳过扫描与打包（不影响 `agy acp` 自身加载的原生技能）。
fn build_vscode_settings_json(
  existing : Json?,
  address~ : String,
  name~ : String,
  disable_skills~ : Bool,
) -> Json {
  let root : Map[String, Json] = match existing {
    Some(Object(map)) => map.copy()
    _ => {}
  }

  let host_entry : Map[String, Json] = {
    "address": Json::string(address),
    "name": Json::string(name),
  }
  root["chat.remoteAgentHosts"] = Json::array([Json::object(host_entry)])

  if disable_skills {
    root["chat.useAgentSkills"] = Json::boolean(false)
    let locations : Map[String, Json] = match
      root.get("chat.agentSkillsLocations") {
      Some(Object(existing_locs)) => existing_locs.copy()
      _ => {}
    }
    locations["~/.copilot/skills"] = Json::boolean(false)
    locations["~/.agents/skills"] = Json::boolean(false)
    locations["~/.claude/skills"] = Json::boolean(false)
    root["chat.agentSkillsLocations"] = Json::object(locations)
  }

  Json::object(root)
}

///|
async fn write_vscode_profile_settings(
  profile_dir : String,
  address~ : String,
  name~ : String,
  disable_skills~ : Bool,
) -> String {
  let user_dir = join_path(profile_dir, "User")
  @fs.mkdir(user_dir, recursive=true, allow_exist=true)
  let settings_path = join_path(user_dir, "settings.json")

  let existing : Json? = if @fs.exists(settings_path) {
    let raw = @fs.read_file(settings_path).text() catch {
      err => {
        if @async.is_being_cancelled() {
          raise err
        }
        ""
      }
    }
    if raw.length() > 0 {
      Some(@json.parse(raw)) catch {
        _ => None
      }
    } else {
      None
    }
  } else {
    None
  }

  let settings = build_vscode_settings_json(
    existing,
    address~,
    name~,
    disable_skills~,
  )
  let body = "\{settings.stringify(indent=2)}\n"
  @fs.write_file(settings_path, body, create_mode=CreateOrTruncate)
  settings_path
}

///|
/// 构造拉起 VS Code Agents Window 的跨平台命令。
/// 默认附带 `--skip-sessions-welcome`，在全新隔离 `--user-data-dir` 下直接跳过首次 Copilot/GitHub 登录弹窗。
#cfg(platform="windows")
fn build_vscode_command(
  code_cmd : String,
  profile_dir : String,
  workspace : String,
) -> (String, Array[String]) {
  let vscode_args : Array[String] = [
    "--agents", "--skip-sessions-welcome", "--new-window", "--user-data-dir", profile_dir,
    workspace,
  ]
  if code_cmd == "code" ||
    code_cmd.has_suffix(".cmd") ||
    code_cmd.has_suffix(".bat") {
    let cmd_args : Array[String] = ["/c", code_cmd]
    for arg in vscode_args {
      cmd_args.push(arg)
    }
    ("cmd.exe", cmd_args)
  } else {
    (code_cmd, vscode_args)
  }
}

///|
#cfg(not(platform="windows"))
fn build_vscode_command(
  code_cmd : String,
  profile_dir : String,
  workspace : String,
) -> (String, Array[String]) {
  (
    code_cmd,
    [
      "--agents", "--skip-sessions-welcome", "--new-window", "--user-data-dir", profile_dir,
      workspace,
    ],
  )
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

///|
fn log_with_timestamp(line : String) -> Unit {
  let ts = @ahp.format_iso8601_utc(@env.now().reinterpret_as_int64())
  println("[\{ts}] \{line}")
}

///|
fn format_elapsed_tenths(elapsed_ms : Int64) -> String {
  let clamped = if elapsed_ms < 0L { 0L } else { elapsed_ms }
  let secs = clamped / 1000L
  let tenths = clamped % 1000L / 100L
  "\{secs}.\{tenths}s"
}

///|
async fn write_stderr(text : String) -> Unit {
  @stdio.stderr.write(text) catch {
    err => if @async.is_being_cancelled() { raise err }
  }
}

///|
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
async fn launch_vscode(
  code_cmd : String,
  profile_dir : String,
  workspace : String,
) -> Unit {
  let (bin, args) = build_vscode_command(code_cmd, profile_dir, workspace)
  let exit_code = @process.run(bin, args) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      write_stderr(
        "[warn] failed to launch VS Code (\{bin}): \{err}\n  Please launch manually: \{code_cmd} --agents --skip-sessions-welcome --new-window --user-data-dir \"\{profile_dir}\" \"\{workspace}\"\n",
      )
      return
    }
  }
  if exit_code != 0 {
    write_stderr(
      "[warn] VS Code launcher exited with code \{exit_code}. Bridge server is still running.\n",
    )
  } else {
    println(
      "VS Code Agents Window launched. Press Ctrl+C here to stop agy-ahp.",
    )
  }
}

///|
async fn serve_and_launch(
  opts : LaunchOptions,
  host : @ahp_host.AhpHost,
  config : @ahp_ws.ServerConfig,
  workspace : String,
) -> Unit {
  let srv = @ahp_ws.AhpServer::bind(config, host)
  // 严格把 `defer srv.close()` 放在 `with_task_group` 外层，避免任务取消前关闭底层 socket 触发竞态。
  defer srv.close()

  let actual_port = srv.port()
  let address = srv.vscode_address()
  let profile_dirs : Array[String] = []
  let settings_paths : Array[String] = []
  if opts.windows == 1 {
    let dir = match opts.user_data_dir {
      Some(base) => {
        @fs.mkdir(base, recursive=true, allow_exist=true)
        @fs.realpath(base)
      }
      None => @fs.tmpdir(prefix="agy-ahp-vscode-")
    }
    let settings_path = write_vscode_profile_settings(
      dir,
      address~,
      name=opts.display_name,
      disable_skills=opts.disable_skills,
    )
    profile_dirs.push(dir)
    settings_paths.push(settings_path)
  } else {
    for idx = 1; idx <= opts.windows; idx = idx + 1 {
      let dir = match opts.user_data_dir {
        Some(base) => {
          let numbered = "\{base}-\{idx}"
          @fs.mkdir(numbered, recursive=true, allow_exist=true)
          @fs.realpath(numbered)
        }
        None => @fs.tmpdir(prefix="agy-ahp-vscode-w\{idx}-")
      }
      let settings_path = write_vscode_profile_settings(
        dir,
        address~,
        name=opts.display_name,
        disable_skills=opts.disable_skills,
      )
      profile_dirs.push(dir)
      settings_paths.push(settings_path)
    }
  }

  let mode_label = if opts.mock_mode {
    "Mock Host"
  } else {
    "ACP bridge (\{opts.acp_cmd} \{opts.acp_args.join(" ")})"
  }
  let skills_note = if opts.disable_skills {
    "disabled (chat.useAgentSkills=false + ~/.copilot|agents|claude/skills=false)"
  } else {
    "enabled (--enable-skills)"
  }
  println("agy-ahp ready [\{mode_label}]:")
  println("  Workspace     : \{workspace}")
  println("  AHP WebSocket : \{srv.ws_url()}")
  println("  Health check  : http://127.0.0.1:\{actual_port}/healthz")
  if opts.windows == 1 {
    println("  VS Code dir   : \{profile_dirs[0]}")
    println("  Settings file : \{settings_paths[0]}")
  } else {
    for i = 0; i < profile_dirs.length(); i = i + 1 {
      println("  VS Code dir #\{i + 1}: \{profile_dirs[i]}")
      println("  Settings    #\{i + 1}: \{settings_paths[i]}")
    }
  }
  println("  VS Code skills: \{skills_note}")

  if opts.no_launch {
    for dir in profile_dirs {
      println(
        "  Manual launch : \{opts.code_cmd} --agents --skip-sessions-welcome --new-window --user-data-dir \"\{dir}\" \"\{workspace}\"",
      )
    }
  }

  @async.with_task_group(async fn(group) {
    if !opts.no_launch {
      for dir in profile_dirs {
        group.spawn_bg(no_wait=true, async fn() {
          launch_vscode(opts.code_cmd, dir, workspace)
        })
      }
    }
    srv.run()
  })
}

///|
async fn main {
  let opts = parse_launch_args(@env.args()) catch {
    err => {
      println("error: \{err}")
      print_usage()
      @env.exit(2)
    }
  }
  if opts.show_help {
    print_usage()
    return
  }

  let workspace = resolve_workspace_dir(opts.workspace) catch {
    err => {
      println("error: \{err}")
      @env.exit(2)
    }
  }
  let workspace_uri = @ahp_host.path_to_file_uri(workspace)

  let startup_active : Ref[Bool] = Ref(!opts.mock_mode)
  let startup_stderr : Array[String] = []
  let stage_ref : Ref[String] = Ref("Starting \{opts.acp_cmd}...")

  let on_log : ((String) -> Unit)? = Some(fn(line) {
    if startup_active.val {
      if line.has_prefix("[acp stderr]") && startup_stderr.length() < 12 {
        startup_stderr.push(line)
      }
      return
    }
    log_with_timestamp(line)
  })

  let host = if opts.mock_mode {
    @ahp_host.AhpHost::new_mock(
      default_directory=workspace_uri,
      allowed_roots=[workspace],
      on_log?,
    )
  } else {
    @bridge.new_acp_host(
      command=opts.acp_cmd,
      args=opts.acp_args,
      provider=opts.provider,
      display_name=opts.display_name,
      auth_method?=opts.acp_auth_method,
      default_directory=workspace_uri,
      allowed_roots=[workspace],
      strict_startup=true,
      on_startup_stage=stage => stage_ref.val = stage,
      on_log?,
    )
  }

  let config = @ahp_ws.ServerConfig::{
    host: "127.0.0.1",
    port: opts.port,
    ws_path: @ahp_ws.default_ws_path,
    auth_token: opts.auth_token,
    allowed_origins: [@ahp_ws.default_vscode_origin],
    wire_tap: opts.verbose,
    on_log,
  }

  if opts.mock_mode {
    serve_and_launch(opts, host, config, workspace)
    return
  }

  let started_ms = @env.now().reinterpret_as_int64()
  host.with_background_group(auto_start=false, async fn() {
    @async.with_task_group(async fn(ui_group) {
      ui_group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
        run_status_spinner(started_ms, stage_ref)
      })
      host.start_background()
      ui_group.return_immediately(())
    })
    startup_active.val = false
    let elapsed = format_elapsed_tenths(
      @env.now().reinterpret_as_int64() - started_ms,
    )
    write_stderr(
      "\r[ok] \{opts.acp_cmd} authenticated and ready (\{elapsed})                    \n",
    )
    serve_and_launch(opts, host, config, workspace)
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
        write_stderr("[error] launcher failed: \{msg}\n")
      }
      @env.exit(1)
    }
  }
}
