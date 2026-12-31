///|
/// 单条 JSON-RPC 连接的参数校验、握手与方法分发（无 `Router` 黑盒，显式 `match` 一目了然）。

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
fn require_root_channel(obj : Map[String, Json]) -> Unit raise @moonjrpc.Failed {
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
fn AhpHost::handle_ping(
  _self : AhpHost,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "ping")
  require_root_channel(obj)
  Json::null()
}

///|
/// 通过握手报文中的 `clientInfo.name` 或 VS Code 专属 `_meta` 识别 VS Code 客户端。
fn identifies_vscode_client(obj : Map[String, Json]) -> Bool {
  if obj.get("clientInfo") is Some(Object(info)) &&
    info.get("name") is Some(String(name)) {
    if name == "vscode-agents-window" || name == "vscode-editor-window" {
      return true
    }
  }
  if obj.get("_meta") is Some(Object(meta)) {
    if meta.contains("vscode.telemetryLevel") ||
      meta.contains("vscode.clientConnectionKind") {
      return true
    }
  }
  false
}

///|
fn AhpHost::handle_initialize(
  self : AhpHost,
  client : ConnectedClient,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "initialize")
  require_root_channel(obj)
  let client_id = require_string(obj, "clientId")
  let offered = require_string_array(obj, "protocolVersions")
  let initial_subs = optional_string_array(obj, "initialSubscriptions")

  let negotiated : String? = @ahp.negotiate_protocol_version(offered) catch {
    @ahp.InvalidProtocolVersion(bad) =>
      @rpc.invalid_params_error("invalid protocol version: \{bad}")
  }
  guard negotiated is Some(protocol_version) else {
    @rpc.unsupported_protocol_version_error(@ahp.supported_protocol_versions)
  }

  let snapshots : Array[@ahp.Snapshot] = []
  for channel in initial_subs {
    match self.snapshot_for(channel) {
      Some(snap) => snapshots.push(snap)
      None => @rpc.session_not_found_error(channel)
    }
  }

  client.initialized = true
  client.client_id = client_id
  client.is_vscode = identifies_vscode_client(obj)
  client.subscriptions.clear()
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
/// 处理 `subscribe`：返回指定频道快照并记录订阅（收到 `flowControl` 提议时按规范省略 `flowControl` 走普通投递）。
fn AhpHost::handle_subscribe(
  self : AhpHost,
  client : ConnectedClient,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "subscribe")
  let channel = require_string(obj, "channel")
  guard self.snapshot_for(channel) is Some(snapshot) else {
    @rpc.session_not_found_error(channel)
  }
  client.subscriptions.insert(channel)
  Json::object({ "snapshot": snapshot.to_json() })
}

///|
fn AhpHost::handle_resolve_session_config(
  self : AhpHost,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let obj = require_object(params, "resolveSessionConfig")
  require_root_channel(obj)
  let merged : Map[String, Json] = Map([])
  for k, v in self.session_config_defaults {
    merged[k] = v
  }
  match obj.get("config") {
    Some(Object(cfg)) =>
      for k, v in cfg {
        merged[k] = v
      }
    None | Some(Null) => ()
    Some(_) => @rpc.invalid_params_error("field 'config' must be an object")
  }
  Json::object({
    "schema": self.session_config_schema,
    "values": Json::object(merged),
  })
}

///|
fn handle_unsubscribe(client : ConnectedClient, params : Json?) -> Unit {
  if params is Some(Object(obj)) && obj.get("channel") is Some(String(channel)) {
    client.subscriptions.remove(channel)
  }
}

///|
/// 在单条 JSON-RPC `@rpc.Endpoint` 上运行 AHP 服务端主循环。
pub async fn AhpHost::serve_connection(
  self : AhpHost,
  endpoint : @rpc.Endpoint,
) -> Unit {
  let conn_id = self.next_conn_id
  self.next_conn_id += 1
  let client = ConnectedClient::{
    endpoint,
    initialized: false,
    client_id: "unknown",
    is_vscode: false,
    subscriptions: Set([]),
  }
  self.clients[conn_id] = client
  defer self.clients.remove(conn_id)

  @async.with_task_group(async fn(group) {
    endpoint.run(
      on_request=async fn(meth, params) {
        match meth {
          "ping" => self.handle_ping(params)
          "initialize" => self.handle_initialize(client, params)
          "reconnect" => self.handle_reconnect(client, params)
          _ => {
            if !client.initialized {
              @rpc.rpc_error(
                -32000, "connection not initialized; call initialize first",
              )
            }
            match meth {
              "listSessions" => self.handle_list_sessions(client, params)
              "subscribe" => self.handle_subscribe(client, params)
              "resolveSessionConfig" =>
                self.handle_resolve_session_config(params)
              "resourceResolve" => self.handle_resource_resolve(params)
              "resourceList" => self.handle_resource_list(params)
              "resourceRead" => self.handle_resource_read(params)
              "createSession" =>
                self.handle_create_session(group, client, params)
              "disposeSession" => self.handle_dispose_session(client, params)
              "fetchTurns" => self.handle_fetch_turns(params)
              "dispatchAction" => {
                self.handle_dispatch_action(group, client, params)
                Json::null()
              }
              "unsubscribe" => {
                handle_unsubscribe(client, params)
                Json::null()
              }
              _ => @rpc.method_not_found_error(meth)
            }
          }
        }
      },
      on_notify=async fn(meth, params) {
        if !client.initialized {
          return
        }
        match meth {
          "unsubscribe" => handle_unsubscribe(client, params)
          "dispatchAction" => self.handle_dispatch_action(group, client, params)
          _ => ()
        }
      },
    )
  })
}
