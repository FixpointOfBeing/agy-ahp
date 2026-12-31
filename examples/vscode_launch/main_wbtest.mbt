///|
test "parse_launch_args defaults and flags" {
  let defaults = parse_launch_args(["vscode_launch"])
  assert_eq(defaults.workspace, None)
  assert_eq(defaults.port, 0)
  assert_eq(defaults.auth_token.length(), 32)
  assert_eq(defaults.mock_mode, false)
  assert_eq(defaults.disable_skills, true)
  assert_eq(defaults.acp_cmd, "agy")
  assert_eq(defaults.acp_args, ["acp"])

  let custom = parse_launch_args([
    "vscode_launch", "--mock", "--port", "18766", "--enable-skills", "--no-launch",
    "demo-ws",
  ])
  assert_eq(custom.workspace, Some("demo-ws"))
  assert_eq(custom.port, 18766)
  assert_eq(custom.auth_token.length(), 32)
  assert_true(custom.auth_token != defaults.auth_token)
  assert_eq(custom.mock_mode, true)
  assert_eq(custom.disable_skills, false)
  assert_eq(custom.no_launch, true)

  // 不允许通过 `--token` 命令行参数传入令牌
  let token_flag_rejected = try {
    let _ = parse_launch_args(["vscode_launch", "--token", "weak"])
    false
  } catch {
    _ => true
  }
  assert_true(token_flag_rejected)
}

///|
test "build_vscode_settings_json disables skills by default and preserves existing keys" {
  let existing = Json::object({ "editor.fontSize": Json::number(14.0) })
  let settings = build_vscode_settings_json(
    Some(existing),
    address="127.0.0.1:18765/ahp?token=demo-token",
    name="Antigravity (agy-ahp)",
    disable_skills=true,
  )
  guard settings is Object(map) else { fail("expected JSON object") }
  assert_eq(map.get("editor.fontSize"), Some(Json::number(14.0)))
  assert_eq(map.get("chat.useAgentSkills"), Some(Json::boolean(false)))
  guard map.get("chat.agentSkillsLocations") is Some(Object(locs)) else {
    fail("expected chat.agentSkillsLocations object")
  }
  assert_eq(locs.get("~/.copilot/skills"), Some(Json::boolean(false)))
  assert_eq(locs.get("~/.agents/skills"), Some(Json::boolean(false)))
  assert_eq(locs.get("~/.claude/skills"), Some(Json::boolean(false)))
  guard map.get("chat.remoteAgentHosts") is Some(Array(hosts)) else {
    fail("expected chat.remoteAgentHosts array")
  }
  assert_eq(hosts.length(), 1)
  guard hosts[0] is Object(entry) else { fail("expected host object") }
  assert_eq(
    entry.get("address"),
    Some(Json::string("127.0.0.1:18765/ahp?token=demo-token")),
  )
  assert_eq(entry.get("name"), Some(Json::string("Antigravity (agy-ahp)")))
  assert_eq(entry.get("connectionToken"), None)

  let with_skills = build_vscode_settings_json(
    None,
    address="127.0.0.1:18765/ahp?token=demo-token",
    name="Demo",
    disable_skills=false,
  )
  guard with_skills is Object(map2) else { fail("expected JSON object") }
  assert_eq(map2.get("chat.useAgentSkills"), None)
}

///|
test "build_vscode_command includes agents window and user-data-dir flags" {
  let (bin, args) = build_vscode_command(
    "code", "demo-profile", "demo-workspace",
  )
  assert_true(bin.length() > 0)
  assert_true(args.contains("--agents"))
  assert_true(args.contains("--skip-sessions-welcome"))
  assert_true(args.contains("--new-window"))
  assert_true(args.contains("--user-data-dir"))
  assert_true(args.contains("demo-profile"))
  assert_true(args.contains("demo-workspace"))
}

///|
async test "write_vscode_profile_settings creates User/settings.json" {
  let profile_dir = @fs.tmpdir(prefix="agy-ahp-vscode-test-")
  defer @fs.rmdir(profile_dir, recursive=true, allow_missing=true)

  let path = write_vscode_profile_settings(
    profile_dir,
    address="127.0.0.1:19999/ahp?token=test-tok",
    name="Test Agent",
    disable_skills=true,
  )
  assert_true(@fs.exists(path))
  let parsed = @json.parse(@fs.read_file(path).text())
  guard parsed is Object(map) else { fail("expected JSON object") }
  assert_eq(map.get("chat.useAgentSkills"), Some(Json::boolean(false)))
}
