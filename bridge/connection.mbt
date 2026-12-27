///|
/// 单条 WebSocket 客户端连接的本地状态（类似 Rust 里每个连接 task 独占的 struct）。
priv struct ClientState {
  mut initialized : Bool
  subscriptions : Set[String]
}

///|
fn ClientState::new() -> ClientState {
  ClientState::{ initialized: false, subscriptions: Set([]) }
}

///|
fn require_object(
  params : Json?,
  meth : String,
) -> Map[String, Json] raise @moonjrpc.Failed {
  match params {
    Some(Object(obj)) => obj
    _ => @rpc.invalid_params_error("expected object params for \{meth}")
  }
}

///|
fn require_string(
  obj : Map[String, Json],
  field : String,
) -> String raise @moonjrpc.Failed {
  match obj.get(field) {
    Some(String(val)) => val
    _ => @rpc.invalid_params_error("missing or non-string field '\{field}'")
  }
}

///|
fn require_root_channel(
  obj : Map[String, Json],
) -> Unit raise @moonjrpc.Failed {
  let channel = require_string(obj, "channel")
  if channel != @ahp.root_channel {
    @rpc.invalid_params_error("expected channel '\{@ahp.root_channel}'")
  }
}

///|
fn require_string_array(
  obj : Map[String, Json],
  field : String,
) -> Array[String] raise @moonjrpc.Failed {
  guard obj.get(field) is Some(Array(items)) else {
    @rpc.invalid_params_error("missing or non-array field '\{field}'")
  }
  let out : Array[String] = []
  for item in items {
    match item {
      String(s) => out.push(s)
      _ => @rpc.invalid_params_error("field '\{field}' must contain strings")
    }
  }
  out
}

///|
fn optional_string_array(
  obj : Map[String, Json],
  field : String,
) -> Array[String] raise @moonjrpc.Failed {
  match obj.get(field) {
    None | Some(Null) => []
    Some(Array(items)) => {
      let out : Array[String] = []
      for item in items {
        match item {
          String(s) => out.push(s)
          _ =>
            @rpc.invalid_params_error("field '\{field}' must contain strings")
        }
      }
      out
    }
    _ => @rpc.invalid_params_error("field '\{field}' must be an array")
  }
}

///|
/// 处理 `ping`：按 AHP 规范，无论是否完成 `initialize` 都必须响应。
fn AhpHost::handle_ping(
  _self : AhpHost,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "ping")
  require_root_channel(obj)
  Json::null()
}

///|
/// 处理 `initialize`：协商协议版本、登记初始订阅并返回对应快照。
fn AhpHost::handle_initialize(
  self : AhpHost,
  client : ClientState,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "initialize")
  require_root_channel(obj)
  let _ = require_string(obj, "clientId")
  let offered = require_string_array(obj, "protocolVersions")
  let initial_subs = optional_string_array(obj, "initialSubscriptions")

  let negotiated : String? = @ahp.negotiate_protocol_version(offered) catch {
    @ahp.InvalidProtocolVersion(bad) =>
      @rpc.invalid_params_error("invalid protocol version: \{bad}")
  }
  guard negotiated is Some(protocol_version) else {
    @rpc.unsupported_protocol_version_error(@ahp.supported_protocol_versions)
  }

  // 先解析全部初始订阅，任一频道不存在时直接报错，不留下半初始化状态
  let snapshots : Array[@ahp.Snapshot] = []
  for channel in initial_subs {
    match self.snapshot_for(channel) {
      Some(snap) => snapshots.push(snap)
      None => @rpc.session_not_found_error(channel)
    }
  }

  client.initialized = true
  for channel in initial_subs {
    client.subscriptions.insert(channel)
  }

  let res = @ahp.InitializeResult::{
    protocol_version,
    server_seq: self.server_seq,
    server_info: self.server_info,
    snapshots,
    default_directory: self.default_directory,
    path_style: self.path_style,
  }
  res.to_json()
}

///|
/// 处理 `listSessions`：M1 阶段暂无会话，返回空列表 `{ "items": [] }`。
fn AhpHost::handle_list_sessions(
  _self : AhpHost,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "listSessions")
  require_root_channel(obj)
  Json::object({ "items": Json::array([]) })
}

///|
/// 处理 `subscribe`：返回指定频道快照并记录订阅（不支持窗口流控）。
fn AhpHost::handle_subscribe(
  self : AhpHost,
  client : ClientState,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "subscribe")
  let channel = require_string(obj, "channel")
  match obj.get("flowControl") {
    None | Some(Null) => ()
    Some(_) =>
      @rpc.invalid_params_error("windowed delivery (flowControl) is not supported")
  }
  guard self.snapshot_for(channel) is Some(snapshot) else {
    @rpc.session_not_found_error(channel)
  }
  client.subscriptions.insert(channel)
  Json::object({ "snapshot": snapshot.to_json() })
}

///|
/// 处理 `resolveSessionConfig`：M1 返回空配置表单，便于 VS Code 正常渲染新建会话界面。
fn AhpHost::handle_resolve_session_config(
  _self : AhpHost,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "resolveSessionConfig")
  require_root_channel(obj)
  let values : Json = match obj.get("config") {
    Some(Object(_) as cfg) => cfg
    None | Some(Null) => Json::object({})
    Some(_) => @rpc.invalid_params_error("field 'config' must be an object")
  }
  let schema = Json::object({
    "type": Json::string("object"),
    "properties": Json::object({}),
  })
  Json::object({ "schema": schema, "values": values })
}

///|
/// 处理 `unsubscribe` 通知（或兼容误作 Request 发来的调用）：移除本地订阅记录。
fn handle_unsubscribe(client : ClientState, params : Json?) -> Unit {
  if params is Some(Object(obj)) {
    if obj.get("channel") is Some(String(channel)) {
      client.subscriptions.remove(channel)
    }
  }
}

///|
/// 在单条 JSON-RPC `Endpoint` 上运行 AHP 服务端主循环，用显式 `match` 分发所有方法。
pub async fn AhpHost::serve_connection(
  self : AhpHost,
  endpoint : @rpc.Endpoint,
) -> Unit {
  let client = ClientState::new()
  endpoint.run(
    on_request=(meth, params) => {
      match meth {
        "ping" => self.handle_ping(params)
        "initialize" => self.handle_initialize(client, params)
        _ => {
          if !client.initialized {
            @rpc.rpc_error(
              -32000,
              "connection not initialized; call initialize first",
            )
          }
          match meth {
            "listSessions" => self.handle_list_sessions(params)
            "subscribe" => self.handle_subscribe(client, params)
            "resolveSessionConfig" => self.handle_resolve_session_config(params)
            "unsubscribe" => {
              handle_unsubscribe(client, params)
              Json::null()
            }
            _ => @rpc.method_not_found_error(meth)
          }
        }
      }
    },
    on_notify=fn(meth, params) {
      match meth {
        "unsubscribe" => handle_unsubscribe(client, params)
        _ => ()
      }
    },
  )
}
