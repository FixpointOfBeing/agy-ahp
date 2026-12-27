///|
/// 响应另一端发来的 Request：执行 `on_request`，并把结果或错误自动包装成回包发回另一端。
async fn Endpoint::reply_to_incoming_call(
  self : Endpoint,
  id : @moonjrpc.Id,
  name : String,
  params : Json?,
  on_request : (async (String, Json?) -> Json)?,
) -> Unit {
  let reply : @moonjrpc.Message = try {
    let result = match on_request {
      Some(handler) => handler(name, params)
      None => method_not_found_error(name)
    }
    @moonjrpc.Message::Reply(id~, result~)
  } catch {
    @moonjrpc.Failed(failure) => @moonjrpc.Message::Refusal(id~, failure~)
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      @moonjrpc.Message::Refusal(id~, failure=@moonjrpc.Failure::{
        code: internal_error,
        message: "Internal error",
        data: None,
      })
    }
  }
  self.send_message(reply)
}

///|
/// 解析并分发单帧原始文本：
/// - 非法 JSON → 返回 -32700 (Parse error)
/// - Batch 数组或非法 JSON-RPC 对象 → 返回 -32600 (Invalid Request)
/// - Reply / Refusal → 唤醒对应的 `call()`
/// - Notice → 按到达顺序同步执行 `on_notify`，保证流式事件不乱序
/// - Call → 放到后台协程执行 `on_request`，避免耗时请求或双向请求阻塞读循环
async fn Endpoint::dispatch_frame(
  self : Endpoint,
  group : @async.TaskGroup[Unit],
  text : String,
  on_request : (async (String, Json?) -> Json)?,
  on_notify : (async (String, Json?) -> Unit)?,
) -> Unit {
  let json : Json = @json.parse(text) catch {
    err => {
      let fail = @moonjrpc.Failure::{
        code: @moonjrpc.parse_error,
        message: "Invalid JSON: \{err}",
        data: None,
      }
      self.send_in_bg(
        group,
        @moonjrpc.Message::Refusal(id=@moonjrpc.Id::Null, failure=fail),
      )
      return
    }
  }
  // AHP 1.2.0 与 ACP v1 均不支持 JSON-RPC Batch 数组，直接返回 -32600
  if json is Array(_) {
    self.send_in_bg(group, @moonjrpc.Message::invalid(Json::null()))
    return
  }
  let msg : @moonjrpc.Message = @json.from_json(json) catch {
    _ => {
      self.send_in_bg(group, @moonjrpc.Message::invalid(json))
      return
    }
  }
  match msg {
    Reply(id~, ..) | Refusal(id~, ..) => self.settle_reply(id, msg)
    Notice(name~, params~) =>
      if on_notify is Some(handler) {
        handler(name, params) catch {
          err => if @async.is_being_cancelled() { raise err }
        }
      }
    Call(id~, name~, params~) =>
      group.spawn_bg(allow_failure=true, async fn() {
        self.reply_to_incoming_call(id, name, params, on_request)
      })
  }
}

///|
/// 驱动收消息主循环，直到另一端断开连接或当前任务被取消。
pub async fn Endpoint::run(
  self : Endpoint,
  on_request? : async (String, Json?) -> Json,
  on_notify? : async (String, Json?) -> Unit,
) -> Unit {
  defer self.close_all_waiting()
  @async.with_task_group(async fn(group) {
    while self.transport.read() is Some(text) {
      self.dispatch_frame(group, text, on_request, on_notify)
    }
    self.close_all_waiting()
  })
}
