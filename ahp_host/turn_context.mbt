///|
/// 自定义 Agent 执行单轮对话时的请求参数与流式控制上下文（`TurnContext`）。
///
/// 第三方 MoonBit 开发者只需实现 `async (TurnContext, TurnRequest) -> Unit`，
/// 调用 `ctx.emit_markdown(...)` / `ctx.request_tool_approval(...)` / `ctx.complete()`，
/// 底层分片编号、纯 Reducer 状态归并、`InputNeeded` 状态切换与多客户端广播均由 `AhpHost` 自动完成。

///|
/// 客户端通过 `chat/turnStarted` 发起的一轮对话请求。
#derive(Eq, Debug)
pub(all) struct TurnRequest {
  session_channel : String
  chat_channel : String
  turn_id : String
  started_at : String
  text : String
  model_id : String?
  working_directories : Array[String]?
}

///|
/// 工具权限审批弹窗中的单个按钮选项（如 Allow / Deny）。
#derive(Eq, Debug)
pub(all) struct PermissionChoice {
  id : String
  label : String
  is_approve : Bool
}

///|
/// 用户在客户端界面点击工具审批按钮后的结果。
#derive(Eq, Debug)
pub(all) enum ApprovalOutcome {
  Approved(String?)
  Denied(String?)
  Cancelled
}

///|
priv struct PendingApproval {
  choices : Array[PermissionChoice]
  reply : @aqueue.Queue[ApprovalOutcome]
}

///|
/// 绑定到单轮进行中对话（`ActiveTurn`）的流式发射器与工具状态跟踪器。
pub struct TurnContext {
  priv host : AhpHost
  priv session_channel : String
  priv chat_channel : String
  priv turn_id : String
  priv started_ms : Int64
  priv mut markdown_part_id : String?
  priv mut reasoning_part_id : String?
  priv started_tools : Set[String]
  priv running_tools : Set[String]
  priv pending_approvals : Map[String, PendingApproval]
}

///|
fn TurnContext::new(
  host : AhpHost,
  session_channel : String,
  chat_channel : String,
  turn_id : String,
  started_ms : Int64,
) -> TurnContext {
  TurnContext::{
    host,
    session_channel,
    chat_channel,
    turn_id,
    started_ms,
    markdown_part_id: None,
    reasoning_part_id: None,
    started_tools: Set([]),
    running_tools: Set([]),
    pending_approvals: {},
  }
}

///|
fn TurnContext::cancel_all_approvals(self : TurnContext) -> Unit {
  for _, pending in self.pending_approvals {
    let _ = pending.reply.try_put(ApprovalOutcome::Cancelled) catch {
      _ => false
    }
  }
  self.pending_approvals.clear()
}

///|
pub fn TurnContext::session_channel(self : TurnContext) -> String {
  self.session_channel
}

///|
pub fn TurnContext::chat_channel(self : TurnContext) -> String {
  self.chat_channel
}

///|
pub fn TurnContext::turn_id(self : TurnContext) -> String {
  self.turn_id
}

///|
/// 判断当前 Turn 是否仍处于活跃状态（未被客户端中途取消）。
pub fn TurnContext::is_active(self : TurnContext) -> Bool {
  self.host.is_turn_active(self.chat_channel, self.turn_id)
}

///|
/// 更新当前对话与所属会话的显示标题，并向所有订阅者广播。
pub async fn TurnContext::set_title(self : TurnContext, title : String) -> Unit {
  self.host.update_chat_and_session_title(self.chat_channel, title)
}

///|
/// 流式追加一段 Markdown 回复文本（自动按需创建 `MarkdownPart` 分片）。
pub async fn TurnContext::emit_markdown(
  self : TurnContext,
  text : String,
) -> Unit {
  if !self.is_active() {
    return
  }
  self.reasoning_part_id = None
  let part_id = match self.markdown_part_id {
    Some(existing) => existing
    None => {
      let created_id = self.host.alloc_part_id("part")
      self.markdown_part_id = Some(created_id)
      self.host.apply_and_broadcast_action(
        self.chat_channel,
        @ahp.action_chat_response_part(
          self.turn_id,
          @ahp.ResponsePart::Markdown(@ahp.MarkdownPart::{
            id: created_id,
            content: "",
          }),
        ),
      )
      created_id
    }
  }
  self.host.apply_and_broadcast_action(
    self.chat_channel,
    @ahp.action_chat_delta(self.turn_id, part_id, text),
  )
}

///|
/// 流式追加一段思考过程（Reasoning）文本（自动按需创建 `ReasoningPart` 分片）。
pub async fn TurnContext::emit_reasoning(
  self : TurnContext,
  text : String,
) -> Unit {
  if !self.is_active() {
    return
  }
  self.markdown_part_id = None
  let part_id = match self.reasoning_part_id {
    Some(existing) => existing
    None => {
      let created_id = self.host.alloc_part_id("thought")
      self.reasoning_part_id = Some(created_id)
      self.host.apply_and_broadcast_action(
        self.chat_channel,
        @ahp.action_chat_response_part(
          self.turn_id,
          @ahp.ResponsePart::Reasoning(@ahp.ReasoningPart::{
            id: created_id,
            content: "",
          }),
        ),
      )
      created_id
    }
  }
  self.host.apply_and_broadcast_action(
    self.chat_channel,
    @ahp.action_chat_reasoning(self.turn_id, part_id, text),
  )
}

///|
/// 注册一个工具调用开始事件（`chat/toolCallStart`，对同一 `tool_call_id` 幂等）。
pub async fn TurnContext::start_tool(
  self : TurnContext,
  tool_call_id : String,
  tool_name : String,
  title : String,
) -> Unit {
  if !self.is_active() || self.started_tools.contains(tool_call_id) {
    return
  }
  self.markdown_part_id = None
  self.reasoning_part_id = None
  self.started_tools.insert(tool_call_id)
  self.host.apply_and_broadcast_action(
    self.chat_channel,
    @ahp.action_chat_tool_call_start(
      self.turn_id,
      tool_call_id,
      tool_name,
      title,
    ),
  )
}

///|
/// 标记免审批工具已进入执行态（`chat/toolCallReady(confirmed="not-needed")`，对同一 `tool_call_id` 幂等防重）。
pub async fn TurnContext::mark_tool_running(
  self : TurnContext,
  tool_call_id : String,
  tool_name : String,
  title : String,
  tool_input? : String,
) -> Unit {
  if !self.is_active() {
    return
  }
  self.start_tool(tool_call_id, tool_name, title)
  if self.running_tools.contains(tool_call_id) {
    return
  }
  self.running_tools.insert(tool_call_id)
  self.host.apply_and_broadcast_action(
    self.chat_channel,
    @ahp.action_chat_tool_call_ready(
      self.turn_id,
      tool_call_id,
      title,
      tool_input?,
      confirmed="not-needed",
    ),
  )
}

///|
/// 向客户端弹出工具权限审批卡片并挂起等待用户决定（自动将 Chat 状态切为 `InputNeeded`）。
///
/// 默认 10 分钟（`timeout_ms = 600_000`）超时自动按 `Cancelled` 退出，避免客户端静默断连导致 Turn 永久卡死。
pub async fn TurnContext::request_tool_approval(
  self : TurnContext,
  tool_call_id : String,
  tool_name : String,
  title : String,
  choices : Array[PermissionChoice],
  tool_input? : String,
  timeout_ms~ : Int = 600_000,
) -> ApprovalOutcome {
  if !self.is_active() {
    return ApprovalOutcome::Cancelled
  }
  self.start_tool(tool_call_id, tool_name, title)

  // 必须在广播 chat/toolCallReady 之前登记 pending_approvals，
  // 否则极快响应的客户端可能在广播挂起点内发回 confirm，误触发 "not pending" 竞态。
  let reply : @aqueue.Queue[ApprovalOutcome] = @aqueue.Queue(kind=Unbounded)
  self.pending_approvals[tool_call_id] = PendingApproval::{ choices, reply }
  defer self.pending_approvals.remove(tool_call_id)

  let options_json : Array[Json] = choices.map(c => {
    let kind = if c.is_approve { "approve" } else { "deny" }
    Json::object({
      "id": Json::string(c.id),
      "label": Json::string(c.label),
      "kind": Json::string(kind),
    })
  })
  self.host.apply_and_broadcast_action(
    self.chat_channel,
    @ahp.action_chat_tool_call_ready(
      self.turn_id,
      tool_call_id,
      title,
      tool_input?,
      options=options_json,
    ),
  )
  if self.host.chats.get(self.chat_channel) is Some(chat) {
    self.host.sync_chat_summary(chat)
  }

  match @async.with_timeout_opt(timeout_ms, async fn() { reply.get() }) {
    Some(outcome) => outcome
    None => ApprovalOutcome::Cancelled
  }
}

///|
/// 标记工具调用执行完毕（`chat/toolCallComplete`）。
pub async fn TurnContext::complete_tool(
  self : TurnContext,
  tool_call_id : String,
  success : Bool,
  title : String,
  output_text? : String,
) -> Unit {
  if !self.is_active() {
    return
  }
  self.running_tools.remove(tool_call_id)
  self.host.apply_and_broadcast_action(
    self.chat_channel,
    @ahp.action_chat_tool_call_complete(
      self.turn_id,
      tool_call_id,
      success,
      title,
      output_text?,
    ),
  )
}

///|
/// 上报本轮 Token 用量或上下文窗口使用情况（`chat/usage`）。
pub async fn TurnContext::emit_usage(
  self : TurnContext,
  input_tokens? : Int64,
  output_tokens? : Int64,
  used? : Int64,
  size? : Int64,
) -> Unit {
  if !self.is_active() {
    return
  }
  self.host.apply_and_broadcast_action(
    self.chat_channel,
    @ahp.action_chat_usage(
      self.turn_id,
      input_tokens?,
      output_tokens?,
      used?,
      size?,
    ),
  )
}

///|
fn TurnContext::elapsed_ms(self : TurnContext) -> Int64 {
  let d = now_ms() - self.started_ms
  if d < 0L { 0L } else { d }
}

///|
/// 正常结束本轮 Turn（广播 `chat/turnComplete` 并同步会话摘要）。
pub async fn TurnContext::complete(self : TurnContext) -> Unit {
  self.host.finish_turn(
    self.chat_channel,
    self.turn_id,
    @ahp.action_chat_turn_complete(self.turn_id, self.elapsed_ms()),
  )
}

///|
/// 将本轮 Turn 标记为已取消（广播 `chat/turnCancelled` 并同步会话摘要）。
pub async fn TurnContext::cancel(self : TurnContext) -> Unit {
  self.host.finish_turn(
    self.chat_channel,
    self.turn_id,
    @ahp.action_chat_turn_cancelled(self.turn_id, self.elapsed_ms()),
  )
}

///|
/// 将本轮 Turn 标记为异常失败（广播 `chat/error` 并同步会话摘要）。
pub async fn TurnContext::fail(
  self : TurnContext,
  error_type : String,
  message : String,
) -> Unit {
  self.host.finish_turn(
    self.chat_channel,
    self.turn_id,
    @ahp.action_chat_error(
      self.turn_id,
      self.elapsed_ms(),
      error_type,
      message,
    ),
  )
}
