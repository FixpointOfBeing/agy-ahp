///|
fn short_id(id : String) -> String {
  let buf = StringBuilder()
  let mut count = 0
  for ch in id {
    if count >= 8 {
      break
    }
    buf.write_char(ch)
    count += 1
  }
  buf.to_string()
}

///|
fn json_str(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn json_bool(obj : Map[String, Json], key : String) -> Bool? {
  match obj.get(key) {
    Some(True) => Some(true)
    Some(False) => Some(false)
    _ => None
  }
}

///|
fn json_obj(obj : Map[String, Json], key : String) -> Map[String, Json]? {
  match obj.get(key) {
    Some(Object(map)) => Some(map)
    _ => None
  }
}

///|
fn origin_label(origin : @ahp.ActionOrigin?) -> String {
  match origin {
    Some(orig) => "client=\{short_id(orig.client_id)}"
    None => "server"
  }
}

///|
fn extract_delta_chunk(env : @ahp.ActionEnvelope) -> String? {
  guard env.action is Object(act) else { return None }
  guard json_str(act, "type") is Some("chat/delta") else { return None }
  match json_str(act, "content") {
    Some(chunk) if chunk.length() > 0 => Some(chunk)
    _ => None
  }
}

///|
fn format_sync_action(env : @ahp.ActionEnvelope) -> String? {
  guard env.action is Object(act) else { return None }
  guard json_str(act, "type") is Some(kind) else { return None }
  let seq = env.server_seq
  let who = origin_label(env.origin)
  match kind {
    "session/activeClientSet" => {
      let cid = match json_obj(act, "activeClient") {
        Some(ac) => short_id(json_str(ac, "clientId").unwrap_or("?"))
        None => "?"
      }
      Some("[sync #\{seq}] activeClient joined: \{cid} on \{env.channel}")
    }
    "session/activeClientRemoved" => {
      let cid = short_id(json_str(act, "clientId").unwrap_or("?"))
      Some("[sync #\{seq}] activeClient left: \{cid} on \{env.channel}")
    }
    "session/titleChanged" => {
      let title = json_str(act, "title").unwrap_or("")
      Some("[sync #\{seq}] title -> \"\{title}\" (\{who})")
    }
    "chat/turnStarted" => {
      let text = match json_obj(act, "message") {
        Some(msg) => json_str(msg, "text").unwrap_or("")
        None => ""
      }
      Some("[sync #\{seq}] turnStarted (\{who}): \"\{text}\"")
    }
    "chat/toolCallStart" => {
      let name = json_str(act, "displayName").unwrap_or(
        json_str(act, "toolName").unwrap_or("tool"),
      )
      let id = json_str(act, "toolCallId").unwrap_or("")
      Some("[sync #\{seq}] toolCallStart: \{name} (\{id})")
    }
    "chat/toolCallReady" => {
      let msg = json_str(act, "invocationMessage").unwrap_or("tool")
      if act.get("confirmed") is None {
        Some(
          "[sync #\{seq}] [INPUT NEEDED] toolCallReady awaiting approval: \{msg}",
        )
      } else {
        Some("[sync #\{seq}] toolCallRunning: \{msg}")
      }
    }
    "chat/toolCallConfirmed" => {
      let approved = json_bool(act, "approved").unwrap_or(false)
      let id = json_str(act, "toolCallId").unwrap_or("")
      let verdict = if approved { "APPROVED" } else { "DENIED" }
      Some("[sync #\{seq}] toolCallConfirmed [\{verdict}] (\{who}) \{id}")
    }
    "chat/toolCallComplete" => {
      let id = json_str(act, "toolCallId").unwrap_or("")
      let ok = match json_obj(act, "result") {
        Some(res) => json_bool(res, "success").unwrap_or(true)
        None => true
      }
      let tag = if ok { "OK" } else { "FAILED" }
      Some("[sync #\{seq}] toolCallComplete [\{tag}] \{id}")
    }
    "chat/truncated" => {
      let keep = json_str(act, "turnId").unwrap_or("(all)")
      Some("[sync #\{seq}] chat/truncated (\{who}) keep=\{keep}")
    }
    "chat/turnComplete" => Some("[sync #\{seq}] turnComplete on \{env.channel}")
    "chat/turnCancelled" =>
      Some("[sync #\{seq}] turnCancelled (\{who}) on \{env.channel}")
    "chat/error" => Some("[sync #\{seq}] turnError on \{env.channel}")
    _ => None
  }
}

///|
async fn handle_root_notification(
  meth : String,
  params : Json?,
  to_subscribe : @aqueue.Queue[String],
  emit_line : async (String) -> Unit,
) -> Unit {
  guard params is Some(Object(obj)) else { return }
  match meth {
    "root/sessionAdded" => {
      guard json_obj(obj, "summary") is Some(sum) else { return }
      guard json_str(sum, "resource") is Some(res) else { return }
      let title = json_str(sum, "title").unwrap_or("Untitled")
      emit_line("[observer] + session materialized: \{res} (\"\{title}\")")
      let _ = to_subscribe.try_put(res)
    }
    "root/sessionRemoved" =>
      if json_str(obj, "session") is Some(res) {
        emit_line("[observer] - session removed: \{res}")
      }
    _ => ()
  }
}

///|
async fn subscribe_session_and_chat(
  client : @ahp_client.AhpClient,
  session_uri : String,
  subscribed_chats : Set[String],
  emit_line : async (String) -> Unit,
) -> Unit {
  let snap = client.subscribe(session_uri) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      return
    }
  }
  let sess = @ahp.SessionState::from_json(snap.state) catch { _ => return }
  if subscribed_chats.contains(sess.default_chat) {
    return
  }
  subscribed_chats.insert(sess.default_chat)
  let _ = client.subscribe(sess.default_chat) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      return
    }
  }
  emit_line("[observer] subscribed to \{session_uri} & \{sess.default_chat}")
}

///|
/// Connects a loopback `@ahp_client` observer that subscribes to every
/// materialized session and logs ordered sync actions to stdout.
async fn run_live_sync_observer(ws_url : String) -> Unit {
  let to_subscribe : @aqueue.Queue[String] = @aqueue.Queue(kind=Unbounded)
  let subscribed_sessions : Set[String] = Set([])
  let subscribed_chats : Set[String] = Set([])
  let streaming_inline : Ref[Bool] = Ref(false)

  let emit_line = async fn(line : String) {
    if streaming_inline.val {
      write_stdout("\n")
      streaming_inline.val = false
    }
    write_stdout("\{line}\n")
  }

  let emit_delta = async fn(chunk : String) {
    if !streaming_inline.val {
      write_stdout("[sync stream] ")
      streaming_inline.val = true
    }
    write_stdout(chunk)
  }

  @ahp_ws.with_ws_client(
    ws_url,
    client_id="moonbit-sync-observer",
    on_notification=async fn(meth, params) {
      handle_root_notification(meth, params, to_subscribe, emit_line)
    },
    on_action=async fn(env) {
      match extract_delta_chunk(env) {
        Some(chunk) => emit_delta(chunk)
        None => if format_sync_action(env) is Some(line) { emit_line(line) }
      }
    },
    async fn(client) {
      let init = client.initialize()
      emit_line(
        "[observer] connected as moonbit-sync-observer (AHP \{init.protocol_version})",
      )
      // Consume queued sessions outside on_notification so RPC calls do not
      // block the WebSocket read loop.
      for ;; {
        let session_uri = to_subscribe.get()
        if subscribed_sessions.contains(session_uri) {
          continue
        }
        subscribed_sessions.insert(session_uri)
        subscribe_session_and_chat(
          client, session_uri, subscribed_chats, emit_line,
        )
      }
    },
  )
}
