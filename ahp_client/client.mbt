///|
/// 传输无关的 AHP 1.2.0 异步客户端 SDK（对标官方 Rust `ahp::Client`）。
///
/// 不依赖 WebSocket：可直接承载于内存通道（单测）、stdio、自定义 `@peer.Frames` 或 `ahp_ws` 的 WebSocket 连接之上。
pub struct AhpClient {
  priv endpoint : @rpc.Endpoint
  priv client_id : String
  priv mut next_client_seq : Int64
}

///|
/// 基于任意已建立的 JSON-RPC `@rpc.Endpoint` 创建 `AhpClient`。
pub fn AhpClient::from_endpoint(
  endpoint : @rpc.Endpoint,
  client_id~ : String = "ahp-moonbit-client",
) -> AhpClient {
  AhpClient::{ endpoint, client_id, next_client_seq: 0L }
}

///|
/// 获取底层 `@rpc.Endpoint`（如需发送扩展协议方法时可直接访问）。
pub fn AhpClient::endpoint(self : AhpClient) -> @rpc.Endpoint {
  self.endpoint
}

///|
/// 返回当前客户端标识 `clientId`。
pub fn AhpClient::client_id(self : AhpClient) -> String {
  self.client_id
}

///|
/// 驱动底层收消息主循环：
/// - `action` 通知自动解码为强类型 `@ahp.ActionEnvelope` 回调给 `on_action`；
/// - 其余协议通知（如 `root/sessionAdded` / `root/sessionRemoved`）回调给 `on_notification`。
pub async fn AhpClient::run(
  self : AhpClient,
  on_action? : async (@ahp.ActionEnvelope) -> Unit,
  on_notification? : async (String, Json?) -> Unit,
) -> Unit {
  self.endpoint.run(
    on_notify=async fn(meth, params) {
      if meth == "action" && on_action is Some(cb) && params is Some(raw) {
        let parsed : @ahp.ActionEnvelope? = try {
          Some(@ahp.ActionEnvelope::from_json(raw))
        } catch {
          _ => None
        }
        if parsed is Some(env) {
          cb(env)
          return
        }
      }
      if on_notification is Some(cb) {
        cb(meth, params)
      }
    },
  )
}

///|
/// 发送 `ping` 请求（握手前后均可调用）。
pub async fn AhpClient::ping(self : AhpClient) -> Unit {
  let _ = self.endpoint.call(
    "ping",
    params=Json::object({ "channel": Json::string(@ahp.root_channel) }),
  )
}

///|
/// 发送 `initialize` 握手请求并协商协议版本，返回强类型 `@ahp.InitializeResult`。
pub async fn AhpClient::initialize(
  self : AhpClient,
  protocol_versions~ : Array[String] = @ahp.supported_protocol_versions,
  initial_subscriptions~ : Array[String] = [@ahp.root_channel],
) -> @ahp.InitializeResult {
  let res = self.endpoint.call(
    "initialize",
    params=Json::object({
      "channel": Json::string(@ahp.root_channel),
      "clientId": Json::string(self.client_id),
      "protocolVersions": Json::array(
        protocol_versions.map(v => Json::string(v)),
      ),
      "initialSubscriptions": Json::array(
        initial_subscriptions.map(s => Json::string(s)),
      ),
    }),
  )
  @ahp.InitializeResult::from_json(res)
}

///|
/// 断线重连后发送 `reconnect`，恢复仍存活频道的最新快照列表。
pub async fn AhpClient::reconnect(
  self : AhpClient,
  subscriptions : Array[String],
) -> Array[@ahp.Snapshot] {
  let res = self.endpoint.call(
    "reconnect",
    params=Json::object({
      "channel": Json::string(@ahp.root_channel),
      "clientId": Json::string(self.client_id),
      "subscriptions": Json::array(subscriptions.map(s => Json::string(s))),
    }),
  )
  let out : Array[@ahp.Snapshot] = []
  if res is Object(obj) && obj.get("snapshots") is Some(Array(items)) {
    for item in items {
      out.push(@ahp.Snapshot::from_json(item))
    }
  }
  out
}

///|
/// 列举服务端当前所有活跃会话摘要（`listSessions`）。
pub async fn AhpClient::list_sessions(
  self : AhpClient,
) -> Array[@ahp.SessionSummary] {
  let res = self.endpoint.call(
    "listSessions",
    params=Json::object({ "channel": Json::string(@ahp.root_channel) }),
  )
  let out : Array[@ahp.SessionSummary] = []
  if res is Object(obj) && obj.get("items") is Some(Array(items)) {
    for item in items {
      out.push(@ahp.SessionSummary::from_json(item))
    }
  }
  out
}

///|
/// 订阅指定频道（`ahp-root://` / `ahp-session:...` / `ahp-chat:...`）并返回初始快照。
pub async fn AhpClient::subscribe(
  self : AhpClient,
  channel : String,
) -> @ahp.Snapshot {
  let res = self.endpoint.call(
    "subscribe",
    params=Json::object({ "channel": Json::string(channel) }),
  )
  match res {
    Object(obj) =>
      match obj.get("snapshot") {
        Some(raw) => @ahp.Snapshot::from_json(raw)
        None => raise @ahp.DecodeError("subscribe result missing 'snapshot'")
      }
    _ => raise @ahp.DecodeError("subscribe result must be an object")
  }
}

///|
/// 取消订阅指定频道（`unsubscribe`）。
pub async fn AhpClient::unsubscribe(
  self : AhpClient,
  channel : String,
) -> Unit {
  self.endpoint.notify(
    "unsubscribe",
    params=Json::object({ "channel": Json::string(channel) }),
  )
}

///|
/// 创建新会话（`createSession`）。
pub async fn AhpClient::create_session(
  self : AhpClient,
  channel : String,
  provider? : String,
  working_directories? : Array[String],
  config? : Json,
) -> Unit {
  let params : Map[String, Json] = { "channel": Json::string(channel) }
  if provider is Some(p) {
    params["provider"] = Json::string(p)
  }
  if working_directories is Some(dirs) {
    params["workingDirectories"] = Json::array(dirs.map(d => Json::string(d)))
  }
  if config is Some(cfg) {
    params["config"] = cfg
  }
  let _ = self.endpoint.call("createSession", params=Json::object(params))
}

///|
/// 销毁指定会话（`disposeSession`）。
pub async fn AhpClient::dispose_session(
  self : AhpClient,
  channel : String,
) -> Unit {
  let _ = self.endpoint.call(
    "disposeSession",
    params=Json::object({ "channel": Json::string(channel) }),
  )
}

///|
/// 查询会话配置表单 Schema 与合并后的默认值（`resolveSessionConfig`）。
pub async fn AhpClient::resolve_session_config(
  self : AhpClient,
  config? : Json,
) -> @ahp.ResolvedSessionConfig {
  let params : Map[String, Json] = {
    "channel": Json::string(@ahp.root_channel),
  }
  if config is Some(cfg) {
    params["config"] = cfg
  }
  let res = self.endpoint.call(
    "resolveSessionConfig",
    params=Json::object(params),
  )
  @ahp.ResolvedSessionConfig::from_json(res)
}

///|
/// 探查远程工作区路径元数据（`resourceResolve`）。
pub async fn AhpClient::resource_resolve(
  self : AhpClient,
  uri : String,
  follow_symlinks~ : Bool = true,
) -> @ahp.ResourceMetadata {
  let res = self.endpoint.call(
    "resourceResolve",
    params=Json::object({
      "channel": Json::string(@ahp.root_channel),
      "uri": Json::string(uri),
      "followSymlinks": Json::boolean(follow_symlinks),
    }),
  )
  @ahp.ResourceMetadata::from_json(res)
}

///|
/// 列出远程工作区目录项（`resourceList`）。
pub async fn AhpClient::resource_list(
  self : AhpClient,
  uri : String,
) -> Array[@ahp.DirectoryEntry] {
  let res = self.endpoint.call(
    "resourceList",
    params=Json::object({
      "channel": Json::string(@ahp.root_channel),
      "uri": Json::string(uri),
    }),
  )
  let out : Array[@ahp.DirectoryEntry] = []
  if res is Object(obj) && obj.get("entries") is Some(Array(items)) {
    for item in items {
      out.push(@ahp.DirectoryEntry::from_json(item))
    }
  }
  out
}

///|
/// 读取远程工作区文件内容（`resourceRead`）。
pub async fn AhpClient::resource_read(
  self : AhpClient,
  uri : String,
  encoding? : String,
) -> @ahp.ResourceContent {
  let params : Map[String, Json] = {
    "channel": Json::string(@ahp.root_channel),
    "uri": Json::string(uri),
  }
  if encoding is Some(enc) {
    params["encoding"] = Json::string(enc)
  }
  let res = self.endpoint.call("resourceRead", params=Json::object(params))
  @ahp.ResourceContent::from_json(res)
}

///|
/// 向指定频道派发一条客户端 Action（自动分配单调递增的 `clientSeq` 并返回该序号）。
pub async fn AhpClient::dispatch(
  self : AhpClient,
  channel : String,
  action : Json,
) -> Int64 {
  self.next_client_seq += 1L
  let seq = self.next_client_seq
  self.endpoint.notify(
    "dispatchAction",
    params=Json::object({
      "channel": Json::string(channel),
      "clientSeq": Json::number(seq.to_double()),
      "action": action,
    }),
  )
  seq
}

///|
/// 便捷方法：向对话频道发起新 Turn（`chat/turnStarted`），未指定 `started_at` 时自动填充当前 UTC 时间。
pub async fn AhpClient::start_turn(
  self : AhpClient,
  chat_channel : String,
  turn_id : String,
  text : String,
  started_at? : String,
  model_id? : String,
  provider? : String,
) -> Int64 {
  let ts = match started_at {
    Some(s) => s
    None => @ahp.format_iso8601_utc(@env.now().reinterpret_as_int64())
  }
  self.dispatch(
    chat_channel,
    @ahp.action_chat_turn_started(turn_id, ts, text, model_id?, provider?),
  )
}

///|
/// 便捷方法：取消进行中的 Turn（`chat/turnCancelled`）。
pub async fn AhpClient::cancel_turn(
  self : AhpClient,
  chat_channel : String,
  turn_id : String,
  duration~ : Int64 = 0L,
) -> Int64 {
  self.dispatch(
    chat_channel,
    @ahp.action_chat_turn_cancelled(turn_id, duration),
  )
}

///|
/// 便捷方法：批准或拒绝挂起的工具调用权限请求（`chat/toolCallConfirmed`）。
pub async fn AhpClient::confirm_tool_call(
  self : AhpClient,
  chat_channel : String,
  turn_id : String,
  tool_call_id : String,
  approved : Bool,
  selected_option_id? : String,
  reason? : String,
) -> Int64 {
  self.dispatch(
    chat_channel,
    @ahp.action_chat_tool_call_confirmed(
      turn_id,
      tool_call_id,
      approved,
      selected_option_id?,
      reason?,
    ),
  )
}
