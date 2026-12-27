///|
/// AHP 状态宿主（当前 M1 为内存态 Mock Host，后续 M2/ACP 会在此逐步接入会话与真实 Agent）。
pub struct AhpHost {
  priv server_seq : Int64
  priv server_info : @ahp.ServerInfo
  priv root_state : @ahp.RootState
  priv default_directory : String?
  priv path_style : String?
}

///|
/// 创建一个包含单个 Mock Agent（Antigravity）的 `AhpHost`，用于 M1 垂直切片联调。
pub fn AhpHost::new_mock(
  default_directory? : String,
  server_version~ : String = "0.1.0",
) -> AhpHost {
  let mock_model = @ahp.SessionModelInfo::{
    id: "mock-default",
    provider: "antigravity",
    name: "Antigravity Default (Mock)",
  }
  let mock_agent = @ahp.AgentInfo::{
    provider: "antigravity",
    display_name: "Antigravity (Mock)",
    description: "Google Antigravity ACP bridge (M1 mock host)",
    models: [mock_model],
  }
  let root_state = @ahp.RootState::{
    agents: [mock_agent],
    active_sessions: 0,
  }
  AhpHost::{
    server_seq: 0,
    server_info: @ahp.ServerInfo::{ name: "agy-ahp", version: server_version },
    root_state,
    default_directory,
    path_style: Some("posix"),
  }
}

///|
/// 返回当前全局单调递增序列号 `serverSeq`（供 `/healthz` 和快照使用）。
pub fn AhpHost::server_seq(self : AhpHost) -> Int64 {
  self.server_seq
}

///|
/// 生成 `ahp-root://` 的当前状态快照。
pub fn AhpHost::root_snapshot(self : AhpHost) -> @ahp.Snapshot {
  @ahp.Snapshot::{
    resource: @ahp.root_channel,
    state: self.root_state.to_json(),
    from_seq: self.server_seq,
  }
}

///|
/// 按频道 URI 查找快照；M1 仅存在 `ahp-root://`，其余频道返回 `None`。
pub fn AhpHost::snapshot_for(self : AhpHost, channel : String) -> @ahp.Snapshot? {
  if channel == @ahp.root_channel {
    Some(self.root_snapshot())
  } else {
    None
  }
}
