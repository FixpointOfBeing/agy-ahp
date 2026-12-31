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
fn build_vscode_settings_json(
  existing : Json?,
  address~ : String,
  name~ : String,
  disable_skills~ : Bool,
) -> Json {
  let root : Map[String, Json] = match existing {
    Some(Object(map)) => map.copy()
    _ => Map([])
  }
  root["chat.remoteAgentHosts"] = Json::array([
    Json::object({
      "address": Json::string(address),
      "name": Json::string(name),
    }),
  ])
  if disable_skills {
    root["chat.useAgentSkills"] = Json::boolean(false)
    let locations : Map[String, Json] = match
      root.get("chat.agentSkillsLocations") {
      Some(Object(existing_locs)) => existing_locs.copy()
      _ => Map([])
    }
    locations["~/.copilot/skills"] = Json::boolean(false)
    locations["~/.agents/skills"] = Json::boolean(false)
    locations["~/.claude/skills"] = Json::boolean(false)
    root["chat.agentSkillsLocations"] = Json::object(locations)
  }
  Json::object(root)
}

///|
async fn read_existing_json(path : String) -> Json? {
  if !@fs.exists(path) {
    return None
  }
  let raw = @fs.read_file(path).text() catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      return None
    }
  }
  if raw.length() == 0 {
    return None
  }
  Some(@json.parse(raw)) catch {
    _ => None
  }
}

///|
async fn write_vscode_profile_settings(
  profile_dir : String,
  address~ : String,
  name~ : String,
  disable_skills~ : Bool,
) -> Unit {
  let user_dir = join_path(profile_dir, "User")
  @fs.mkdir(user_dir, recursive=true, allow_exist=true)
  let settings_path = join_path(user_dir, "settings.json")
  let existing = read_existing_json(settings_path)
  let settings = build_vscode_settings_json(
    existing,
    address~,
    name~,
    disable_skills~,
  )
  @fs.write_file(
    settings_path,
    "\{settings.stringify(indent=2)}\n",
    create_mode=CreateOrTruncate,
  )
}

///|
async fn prepare_vscode_profiles(
  opts : DemoOptions,
  address~ : String,
) -> Array[String] {
  let profile_dirs : Array[String] = []
  for idx = 1; idx <= opts.windows; idx = idx + 1 {
    let dir = match opts.user_data_dir {
      Some(base) => {
        let target = if opts.windows == 1 { base } else { "\{base}-\{idx}" }
        @fs.mkdir(target, recursive=true, allow_exist=true)
        @fs.realpath(target)
      }
      None => @fs.tmpdir(prefix="agy-ahp-sync-w\{idx}-")
    }
    write_vscode_profile_settings(
      dir,
      address~,
      name=opts.display_name,
      disable_skills=opts.disable_skills,
    )
    profile_dirs.push(dir)
  }
  profile_dirs
}

///|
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
fn format_vscode_command_hint(
  code_cmd : String,
  profile_dir : String,
  workspace : String,
) -> String {
  "\{code_cmd} --agents --skip-sessions-welcome --new-window --user-data-dir \"\{profile_dir}\" \"\{workspace}\""
}

///|
async fn launch_vscode(
  code_cmd : String,
  profile_dir : String,
  workspace : String,
  window_index : Int32,
) -> Unit {
  let (bin, args) = build_vscode_command(code_cmd, profile_dir, workspace)
  let exit_code = @process.run(bin, args) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      write_stderr(
        "[warn] failed to launch VS Code Window #\{window_index} (\{bin}): \{err}\n",
      )
      return
    }
  }
  if exit_code != 0 {
    write_stderr(
      "[warn] VS Code Window #\{window_index} launcher exited with code \{exit_code}.\n",
    )
  }
}
