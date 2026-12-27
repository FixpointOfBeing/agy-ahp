///|
/// 辅助断言：验证 `negotiate_protocol_version(offered)` 返回期望结果。
fn assert_negotiated(offered : Array[String], expected : String?) -> Unit raise {
  let actual = @ahp.negotiate_protocol_version(offered)
  assert_eq(actual, expected)
}

///|
/// 辅助断言：验证包含非法版本字符串时抛出 `InvalidProtocolVersion`。
fn assert_invalid_version(offered : Array[String]) -> Unit raise {
  let failed : Bool = try {
    let _ = @ahp.negotiate_protocol_version(offered)
    false
  } catch {
    @ahp.InvalidProtocolVersion(_) => true
  }
  assert_true(failed)
}

///|
test "negotiate_protocol_version matches official compatibility corpus" {
  // 对照 .x/agent-host-protocol/types/test-cases/version-negotiation.json 全部 13 条合法用例
  assert_negotiated([], None)
  assert_negotiated(["0.9.0"], Some("0.9.0"))
  assert_negotiated(["1.0.0"], Some("1.0.0"))
  assert_negotiated(["0.9.0", "1.0.0"], Some("1.0.0"))
  assert_negotiated(["1.0.0", "0.9.0"], Some("1.0.0"))
  assert_negotiated(["1.1.0", "1.0.0", "0.9.0"], Some("1.1.0"))
  assert_negotiated(["1.2.0", "1.1.0", "1.0.0", "0.9.0"], Some("1.2.0"))
  assert_negotiated(["0.9.8", "0.9.10"], Some("0.9.10"))
  assert_negotiated(["1.1.0", "1.10.0", "1.2.99"], Some("1.10.0"))
  assert_negotiated(["1.2.99", "1.10.0", "1.1.0"], Some("1.10.0"))
  assert_negotiated(["2.0.0", "0.10.0", "0.8.99"], None)
  assert_negotiated(["2.0.0", "0.10.0", "0.9.1"], Some("0.9.1"))
  assert_negotiated(["1.0.0", "1.0.0"], Some("1.0.0"))
}

///|
test "negotiate_protocol_version rejects malformed SemVer strings" {
  // 对照 .x/agent-host-protocol/types/test-cases/version-negotiation.json 全部 11 条非法用例
  assert_invalid_version(["1.0"])
  assert_invalid_version(["1.0.0.0"])
  assert_invalid_version(["01.0.0"])
  assert_invalid_version(["1.00.0"])
  assert_invalid_version(["1.0.01"])
  assert_invalid_version(["1.0.0-beta"])
  assert_invalid_version(["1.0.0+build"])
  assert_invalid_version([" 1.0.0"])
  assert_invalid_version(["1.0.0\n"])
  assert_invalid_version(["1.-1.0"])
  assert_invalid_version(["1.0.0", "invalid"])
}

///|
test "RootState, Snapshot, and InitializeResult serialize to AHP 1.2.0 wire JSON" {
  let root = @ahp.RootState::{
    agents: [
      @ahp.AgentInfo::{
        provider: "antigravity",
        display_name: "Antigravity (Mock)",
        description: "Mock host",
        models: [
          @ahp.SessionModelInfo::{
            id: "mock-default",
            provider: "antigravity",
            name: "Default",
          },
        ],
      },
    ],
    active_sessions: 0,
  }
  let snap = @ahp.Snapshot::{
    resource: @ahp.root_channel,
    state: root.to_json(),
    from_seq: 0,
  }
  let init_res = @ahp.InitializeResult::{
    protocol_version: @ahp.protocol_version,
    server_seq: 0,
    server_info: @ahp.ServerInfo::{ name: "agy-ahp", version: "0.1.0" },
    snapshots: [snap],
    default_directory: Some("file:///tmp"),
    path_style: Some("posix"),
  }

  let expected = Json::object({
    "protocolVersion": Json::string("1.2.0"),
    "serverSeq": Json::number(0.0),
    "serverInfo": Json::object({
      "name": Json::string("agy-ahp"),
      "version": Json::string("0.1.0"),
    }),
    "snapshots": Json::array([
      Json::object({
        "resource": Json::string("ahp-root://"),
        "state": Json::object({
          "agents": Json::array([
            Json::object({
              "provider": Json::string("antigravity"),
              "displayName": Json::string("Antigravity (Mock)"),
              "description": Json::string("Mock host"),
              "models": Json::array([
                Json::object({
                  "id": Json::string("mock-default"),
                  "provider": Json::string("antigravity"),
                  "name": Json::string("Default"),
                }),
              ]),
            }),
          ]),
          "activeSessions": Json::number(0.0),
        }),
        "fromSeq": Json::number(0.0),
      }),
    ]),
    "defaultDirectory": Json::string("file:///tmp"),
    "environment": Json::object({ "pathStyle": Json::string("posix") }),
  })
  assert_eq(init_res.to_json(), expected)
}
