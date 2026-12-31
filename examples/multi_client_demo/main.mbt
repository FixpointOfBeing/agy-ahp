///|
/// Multi-client state sync demo: starts an in-process `agy-ahp` server,
/// attaches a loopback MoonBit `@ahp_client` sync observer, and launches
/// isolated VS Code Agents Windows against the same server.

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
async fn write_stdout(text : String) -> Unit {
  @stdio.stdout.write(text) catch {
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
fn build_host_logger(
  opts : DemoOptions,
  startup_active : Ref[Bool],
  startup_stderr : Array[String],
) -> ((String) -> Unit)? {
  Some(fn(line) {
    if startup_active.val {
      if line.has_prefix("[acp stderr]") && startup_stderr.length() < 12 {
        startup_stderr.push(line)
      }
      return
    }
    if opts.verbose ||
      line.contains("connected") ||
      line.contains("disconnected") ||
      line.contains("rejected") {
      println("[host] \{line}")
    }
  })
}

///|
fn build_host(
  opts : DemoOptions,
  workspace : String,
  workspace_uri : String,
  stage_ref : Ref[String],
  on_log : ((String) -> Unit)?,
) -> @ahp_host.AhpHost {
  if opts.mock_mode {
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
}

///|
fn print_demo_banner(
  opts : DemoOptions,
  actual_port : Int32,
  ws_url : String,
  workspace : String,
  profile_dirs : Array[String],
) -> Unit {
  let mode_label = if opts.mock_mode {
    "Mock Host"
  } else {
    "ACP bridge (\{opts.acp_cmd} \{opts.acp_args.join(" ")})"
  }
  println("================================================================")
  println("agy-ahp Multi-Client Sync Demo ready [\{mode_label}]")
  println("  Workspace     : \{workspace}")
  println("  AHP WebSocket : \{ws_url}")
  println("  Health check  : http://127.0.0.1:\{actual_port}/healthz")
  for i = 0; i < profile_dirs.length(); i = i + 1 {
    println("  VS Code #\{i + 1} dir: \{profile_dirs[i]}")
  }
  if opts.no_launch {
    for i = 0; i < profile_dirs.length(); i = i + 1 {
      let cmd = format_vscode_command_hint(
        opts.code_cmd,
        profile_dirs[i],
        workspace,
      )
      println("  Window #\{i + 1} cmd : \{cmd}")
    }
  }
  println("Press Ctrl+C to stop.")
  println("================================================================")
}

///|
async fn serve_and_run_demo(
  opts : DemoOptions,
  host : @ahp_host.AhpHost,
  config : @ahp_ws.ServerConfig,
  workspace : String,
) -> Unit {
  let srv = @ahp_ws.AhpServer::bind(config, host)
  defer srv.close()

  let actual_port = srv.port()
  let address = srv.vscode_address()
  let ws_url = srv.ws_url()
  let profile_dirs = prepare_vscode_profiles(opts, address~)
  print_demo_banner(opts, actual_port, ws_url, workspace, profile_dirs)

  @async.with_task_group(async fn(group) {
    if !opts.no_observer {
      group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
        @async.sleep(150)
        run_live_sync_observer(ws_url)
      })
    }
    if !opts.no_launch {
      for i = 0; i < profile_dirs.length(); i = i + 1 {
        let dir = profile_dirs[i]
        let win_num = i + 1
        group.spawn_bg(no_wait=true, async fn() {
          // Stagger window launches to avoid Electron initial focus contention.
          if win_num > 1 {
            @async.sleep(400 * (win_num - 1))
          }
          launch_vscode(opts.code_cmd, dir, workspace, win_num)
        })
      }
    }
    srv.run()
  })
}

///|
async fn main {
  let opts = parse_demo_args(@env.args()) catch {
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
  let on_log = build_host_logger(opts, startup_active, startup_stderr)
  let host = build_host(opts, workspace, workspace_uri, stage_ref, on_log)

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
    serve_and_run_demo(opts, host, config, workspace)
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
    serve_and_run_demo(opts, host, config, workspace)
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
        write_stderr("[error] demo failed: \{msg}\n")
      }
      @env.exit(1)
    }
  }
}
