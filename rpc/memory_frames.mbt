///|
/// Paired in-memory `@peer.Frames` transport for fast, deterministic unit tests
/// (analogous to AHP TypeScript's `InMemoryTransport.pair()`).
pub struct MemoryFrames {
  inbox : @aqueue.Queue[String]
  outbox : @aqueue.Queue[String]
}

///|
/// Create two connected `MemoryFrames` halves `(a, b)`.
/// Everything written to `a` is read from `b`, and vice versa.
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
/// Close the outbound side of this half so the peer's `read()` observes EOF (`None`).
pub fn MemoryFrames::close(self : MemoryFrames) -> Unit {
  self.outbox.close()
}

///|
/// Write a raw text frame directly to the peer (useful for testing malformed/batch frames).
pub async fn MemoryFrames::send_raw(self : MemoryFrames, text : String) -> Unit {
  self.outbox.put(text)
}

///|
/// Read the next raw text frame sent by the peer, or `None` once closed.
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
