///|
/// End-to-end AHP client demo: starts a real ACP bridge (`agy acp` by default)
/// behind a loopback `@ahp_ws.AhpServer`, connects with `@ahp_ws.with_ws_client`,
/// sends a user-supplied (or default) prompt, and streams the live response.

///|
let default_prompt : String = "Explain in 3 concise bullet points what Agent Host Protocol (AHP) is and how it differs from Agent Client Protocol (ACP)."

///|
priv struct ClientDemoOptions {
  prompt : String
  workspace : String?
  provider : String
  acp_cmd : String
  acp_args : Array[String]
  acp_auth_method : String?
  show_help : Bool
}

///|
#derive(Eq)
priv enum StreamSection {
  None
  Reasoning
  Response
}

///|
fn print_usage() -> Unit {
  let usage =
    #|client_demo — Run a real ACP-to-AHP turn over loopback WebSocket
    #|
    #|Usage: moon run examples/client_demo -- [options] [prompt...]
    #|  [prompt...]           Prompt to send (default: AHP vs ACP summary question)
    #|  --workspace <dir>     Workspace directory (default: current directory)
    #|  --provider <id>       AHP agent provider ID (default: antigravity)
    #|  --acp-cmd <cmd>       ACP v1 executable (default: agy)
    #|  --acp-arg <arg>       ACP v1 argument (repeatable; default: acp when --acp-cmd is default)
    #|  --auth-method <id>    ACP authenticate methodId (default: first advertised)
    #|  -h, --help            Show this help message
  println(usage)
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
fn parse_args(args : Array[String]) -> ClientDemoOptions raise Failure {
  let prompt_parts : Array[String] = []
  let mut workspace : String? = None
  let mut provider = "antigravity"
  let mut acp_cmd = "agy"
  let mut custom_cmd = false
  let acp_args : Array[String] = []
  let mut acp_auth_method : String? = None
  let mut show_help = false

  let mut i = 1
  while i < args.length() {
    match args[i] {
      "-h" | "--help" => show_help = true
      "--workspace" => {
        workspace = Some(require_arg_value(args, i, "--workspace"))
        i += 1
      }
      "--provider" => {
        provider = require_arg_value(args, i, "--provider")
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
      other =>
        if other.has_prefix("-") {
          fail("unknown argument '\{other}'")
        } else {
          prompt_parts.push(other)
        }
    }
    i += 1
  }

  if !custom_cmd && acp_args.length() == 0 {
    acp_args.push("acp")
  }
  let prompt = if prompt_parts.length() == 0 {
    default_prompt
  } else {
    prompt_parts.join(" ")
  }

  ClientDemoOptions::{
    prompt,
    workspace,
    provider,
    acp_cmd,
    acp_args,
    acp_auth_method,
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

///|
fn format_elapsed_tenths(elapsed_ms : Int64) -> String {
  let clamped = if elapsed_ms < 0L { 0L } else { elapsed_ms }
  let secs = clamped / 1000L
  let tenths = clamped % 1000L / 100L
  "\{secs}.\{tenths}s"
}

///|
async fn write_stdout(text : String) -> Unit {
  @stdio.stdout.write(text) catch {
    err => if @async.is_being_cancelled() { raise err }
  }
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
fn json_str(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn json_int64(obj : Map[String, Json], key : String) -> Int64? {
  match obj.get(key) {
    Some(Number(n, ..)) => Some(n.to_int64())
    _ => None
  }
}

///|
async fn print_turn_summary(turn : @ahp.CompletedTurn) -> Unit {
  if turn.state != @ahp.TurnState::Complete {
    write_stdout("\n[Turn \{turn.state.to_wire_string()}]\n")
    for part in turn.response_parts {
      if part is @ahp.ResponsePart::Error(err_json) {
        write_stdout("[Error] \{err_json.stringify()}\n")
      }
    }
  }
  if turn.usage is Some(Object(u)) {
    let input = json_int64(u, "inputTokens")
    let output = json_int64(u, "outputTokens")
    match (input, output) {
      (Some(inp), Some(out)) =>
        write_stdout("\n[Usage] input=\{inp} tokens, output=\{out} tokens\n")
      _ => ()
    }
  }
}

///|
async fn stream_turn(
  client : @ahp_client.AhpClient,
  chat_uri : String,
  initial_chat : @ahp.ChatState,
  actions : @aqueue.Queue[@ahp.ActionEnvelope],
  prompt : String,
) -> @ahp.ChatState {
  let turn_id = "turn-1"
  write_stdout("[Prompt] \{prompt}\n")
  let _ = client.start_turn(chat_uri, turn_id, prompt)

  let mut chat = initial_chat
  let mut section = StreamSection::None
  let close_section = async fn(cur : StreamSection) -> StreamSection {
    if cur != StreamSection::None {
      write_stdout("\n")
    }
    StreamSection::None
  }

  for ;; {
    let env = actions.get()
    if env.channel != chat_uri {
      continue
    }
    chat = @ahp.reduce_chat(chat, env.action)

    if env.action is Object(act) && json_str(act, "type") is Some(kind) {
      match kind {
        "chat/reasoning" =>
          if json_str(act, "content") is Some(chunk) && chunk.length() > 0 {
            if section != StreamSection::Reasoning {
              let _ = close_section(section)
              write_stdout("\n[Reasoning]\n")
              section = StreamSection::Reasoning
            }
            write_stdout(chunk)
          }
        "chat/delta" =>
          if json_str(act, "content") is Some(chunk) && chunk.length() > 0 {
            if section != StreamSection::Response {
              let _ = close_section(section)
              write_stdout("\n[Response]\n")
              section = StreamSection::Response
            }
            write_stdout(chunk)
          }
        "chat/toolCallReady" =>
          if json_str(act, "toolCallId") is Some(tool_call_id) {
            section = close_section(section)
            let msg = json_str(act, "invocationMessage").unwrap_or("tool")
            if act.get("confirmed") is None {
              write_stdout("\n[Tool] \{msg} (auto-approved)\n")
              let _ = client.confirm_tool_call(
                chat_uri, turn_id, tool_call_id, true,
              )
            } else {
              write_stdout("\n[Tool] \{msg}\n")
            }
          }
        "chat/toolCallComplete" =>
          if json_str(act, "toolCallId") is Some(tool_call_id) {
            section = close_section(section)
            write_stdout("[Tool done] \{tool_call_id}\n")
          }
        _ => ()
      }
    }

    if chat.turns.length() == 1 {
      let _ = close_section(section)
      break
    }
  }
  chat
}

///|
async fn run_client_turn(
  opts : ClientDemoOptions,
  host : @ahp_host.AhpHost,
  workspace_uri : String,
) -> Unit {
  let config = @ahp_ws.ServerConfig::{
    ..@ahp_ws.ServerConfig::default(),
    port: 0,
  }
  let server = @ahp_ws.AhpServer::bind(config, host)
  defer server.close()
  let url = server.ws_url()

  @async.with_task_group(async fn(group) {
    group.spawn_bg(no_wait=true, async fn() { server.run() })

    let actions : @aqueue.Queue[@ahp.ActionEnvelope] = @aqueue.Queue(
      kind=Unbounded,
    )
    @ahp_ws.with_ws_client(
      url,
      client_id="examples-client-demo",
      on_action=env => {
        let _ = actions.try_put(env)
      },
      async fn(client) {
        let init = client.initialize()
        write_stdout(
          "Connected: \{init.server_info.name} (AHP \{init.protocol_version})\n",
        )

        let session_uri = "\{opts.provider}:/client-demo-1"
        client.create_session(session_uri, provider=opts.provider, working_directories=[
          workspace_uri,
        ])
        let sess = @ahp.SessionState::from_json(
          client.subscribe(session_uri).state,
        )
        let chat_uri = sess.default_chat
        let initial_chat = @ahp.ChatState::from_json(
          client.subscribe(chat_uri).state,
        )

        let final_chat = stream_turn(
          client,
          chat_uri,
          initial_chat,
          actions,
          opts.prompt,
        )
        if final_chat.turns.length() > 0 {
          print_turn_summary(final_chat.turns[0])
        }
      },
    )
    group.return_immediately(())
  })
}

///|
async fn main {
  let opts = parse_args(@env.args()) catch {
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
  let startup_active : Ref[Bool] = Ref(true)
  let startup_stderr : Array[String] = []
  let stage_ref : Ref[String] = Ref("Starting \{opts.acp_cmd}...")

  let on_log : ((String) -> Unit)? = Some(fn(line) {
    if startup_active.val &&
      line.has_prefix("[acp stderr]") &&
      startup_stderr.length() < 12 {
      startup_stderr.push(line)
    }
  })

  let host = @bridge.new_acp_host(
    command=opts.acp_cmd,
    args=opts.acp_args,
    provider=opts.provider,
    auth_method?=opts.acp_auth_method,
    default_directory=workspace_uri,
    allowed_roots=[workspace],
    strict_startup=true,
    on_startup_stage=stage => stage_ref.val = stage,
    on_log?,
  )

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
    run_client_turn(opts, host, workspace_uri)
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
        write_stderr("[error] client_demo failed: \{msg}\n")
      }
      @env.exit(1)
    }
  }
}
