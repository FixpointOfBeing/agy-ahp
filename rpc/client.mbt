///|
/// 一条已发出、正在等待另一端回包的 JSON-RPC 请求。
/// `moonbitlang/async` 没有单独的 oneshot 类型，这里用 `aqueue.Queue` 充当单次回包通道。
priv struct PendingCall {
  method_name : String
  reply_channel : @aqueue.Queue[@moonjrpc.Message]
}

///|
/// 将另一端返回的 Reply / Refusal 投递给正在 `call()` 中等待的协程。
fn Endpoint::settle_reply(
  self : Endpoint,
  id : @moonjrpc.Id,
  answer : @moonjrpc.Message,
) -> Unit {
  if self.waiting.get(id.key()) is Some(pending) {
    let _ = pending.reply_channel.try_put(answer) catch { _ => false }
  }
}

///|
/// 连接关闭时唤醒所有仍在等待回复的 `call()`，让它们立即收到 `Closed` 错误。
fn Endpoint::close_all_waiting(self : Endpoint) -> Unit {
  self.closed = true
  for _, pending in self.waiting {
    pending.reply_channel.close(
      error=@moonjrpc.Closed(name=pending.method_name),
    )
  }
}

///|
/// 发送一条 JSON-RPC 请求（带自增 `id`）并等待另一端返回 `result`。
/// 另一端返回 error 对象时抛出 `@moonjrpc.Failed`；超时抛出 `TimedOut`；连接关闭抛出 `Closed`。
pub async fn Endpoint::call(
  self : Endpoint,
  name : String,
  params? : Json,
  timeout_ms? : Int32,
) -> Json {
  if self.closed {
    raise @moonjrpc.Closed(name~)
  }
  self.next_id += 1
  let id = @moonjrpc.Id::int(self.next_id)
  // 给本次请求建一个临时回包通道，挂起等读循环送回结果
  let reply_channel : @aqueue.Queue[@moonjrpc.Message] = @aqueue.Queue::Queue(
    kind=@aqueue.Kind::Unbounded,
  )
  self.waiting[id.key()] = PendingCall::{ method_name: name, reply_channel, }
  defer self.waiting.remove(id.key())

  self.send_message(@moonjrpc.Message::Call(id~, name~, params~))

  let timeout_ms : Int32? = match timeout_ms {
    Some(ms) => Some(ms)
    None => self.timeout_ms
  }
  let answer = match timeout_ms {
    // 没有超时限制：直接一直挂起等回包
    None => reply_channel.get()
    // 有超时限制：最多等 limit 毫秒
    Some(limit) =>
      match @async.with_timeout_opt(limit, async fn() { reply_channel.get() }) {
        Some(msg) => msg
        None => raise @moonjrpc.TimedOut(name~, limit~)
      }
  }
  match answer {
    Reply(result~, ..) => result
    Refusal(failure~, ..) => raise @moonjrpc.Failed(failure)
    _ => raise @moonjrpc.Closed(name~)
  }
}
