///|
/// 成对的内存帧通道，用于快速、确定性的单元测试（不走真实网络或子进程）。
pub struct MemoryFrames {
  inbox : @aqueue.Queue[String]
  outbox : @aqueue.Queue[String]
}

///|
/// 创建一对直连的内存通道 `(a, b)`：写入 `a` 的帧会从 `b` 读出，反之亦然。
pub fn memory_frames_pair() -> (MemoryFrames, MemoryFrames) {
  let a_to_b : @aqueue.Queue[String] = @aqueue.Queue::Queue(
    kind=@aqueue.Kind::Unbounded,
  )
  let b_to_a : @aqueue.Queue[String] = @aqueue.Queue::Queue(
    kind=@aqueue.Kind::Unbounded,
  )
  let a = MemoryFrames::{ inbox: b_to_a, outbox: a_to_b }
  let b = MemoryFrames::{ inbox: a_to_b, outbox: b_to_a }
  (a, b)
}

///|
/// 关闭本端发送通道，使另一端读到 EOF（`None`）。
pub fn MemoryFrames::close(self : MemoryFrames) -> Unit {
  self.outbox.close()
}

///|
/// 直接向另一端写入一帧原始文本（测试畸形 JSON / Batch 报文时很有用）。
pub async fn MemoryFrames::send_raw(self : MemoryFrames, text : String) -> Unit {
  self.outbox.put(text)
}

///|
/// 读取另一端发来的下一帧原始文本；另一端关闭后返回 `None`。
pub async fn MemoryFrames::recv_raw(self : MemoryFrames) -> String? {
  let text = self.inbox.get() catch {
    @aqueue.QueueAlreadyClosed => return None
    err => raise err
  }
  Some(text)
}

///|
pub impl @peer.Frames for MemoryFrames with fn read(
  self : MemoryFrames,
) -> String? {
  self.recv_raw()
}

///|
pub impl @peer.Frames for MemoryFrames with fn write(
  self : MemoryFrames,
  text : String,
) -> Unit {
  self.send_raw(text)
}
