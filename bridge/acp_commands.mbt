///|
/// 内置零 Token 快捷命令（`/context` 查看当前对话上下文占用，`/quota` / `/usage` 查询账号周额度与 5 小时额度）。
/// 在 `bridge` 层直接处理并返回 Markdown，不发送给上游 LLM，不消耗模型额度。

///|
fn match_builtin_command(raw_text : String) -> String? {
  let trimmed = raw_text.trim().to_lower()
  if trimmed == "/context" {
    Some("context")
  } else if trimmed == "/quota" || trimmed == "/usage" {
    Some("quota")
  } else {
    None
  }
}

///|
fn format_int_with_commas(n : Int64) -> String {
  let negative = n < 0L
  let raw = if negative { (-n).to_string() } else { n.to_string() }
  let len = raw.length()
  if len <= 3 {
    return if negative { "-\{raw}" } else { raw }
  }
  let buf = StringBuilder()
  if negative {
    buf.write_char('-')
  }
  let mut i = 0
  for ch in raw {
    if i > 0 && (len - i) % 3 == 0 {
      buf.write_char(',')
    }
    buf.write_char(ch)
    i += 1
  }
  buf.to_string()
}

///|
fn render_progress_bar(fraction : Double, width~ : Int = 20) -> String {
  let clamped = if fraction < 0.0 {
    0.0
  } else if fraction > 1.0 {
    1.0
  } else {
    fraction
  }
  let filled = (clamped * width.to_double() + 0.5).to_int()
  let safe_filled = if filled > width { width } else { filled }
  let empty = width - safe_filled
  "█".repeat(safe_filled) + "░".repeat(empty)
}

///|
fn format_percent_tenths(fraction : Double) -> String {
  let clamped = if fraction < 0.0 {
    0.0
  } else if fraction > 1.0 {
    1.0
  } else {
    fraction
  }
  let tenths = (clamped * 1000.0 + 0.5).to_int()
  let whole = tenths / 10
  let frac = tenths % 10
  "\{whole}.\{frac}%"
}

///|
fn format_context_markdown(acp_sess : AcpChatSession) -> String {
  let model_label = acp_sess.current_model_id.unwrap_or("default")
  let lines : Array[String] = ["### Conversation Context", ""]
  lines.push("- **Model**: `\{model_label}`")

  match (acp_sess.context_used, acp_sess.context_size) {
    (Some(used), Some(size)) if size > 0L => {
      let frac = used.to_double() / size.to_double()
      let bar = render_progress_bar(frac)
      let pct = format_percent_tenths(frac)
      let used_s = format_int_with_commas(used)
      let size_s = format_int_with_commas(size)
      lines.push(
        "- **Context Window**: `\{bar}` **\{pct}** (`\{used_s}` / `\{size_s}` tokens)",
      )
    }
    (Some(used), _) => {
      let used_s = format_int_with_commas(used)
      lines.push("- **Context Used**: `\{used_s}` tokens")
    }
    _ =>
      lines.push(
        "- **Context Window**: *No usage reported yet — send a prompt first to measure context length.*",
      )
  }

  if acp_sess.usage_updates > 0 {
    let in_s = format_int_with_commas(acp_sess.total_input_tokens)
    let out_s = format_int_with_commas(acp_sess.total_output_tokens)
    lines.push(
      "- **Cumulative Tokens** (\{acp_sess.usage_updates} updates): input `\{in_s}` · output `\{out_s}`",
    )
  }
  lines.join("\n")
}

///|
fn window_label(raw_window : String, fallback_name : String) -> String {
  match raw_window {
    "weekly" => "Weekly"
    "5h" => "5-Hour"
    "" => fallback_name
    other => other
  }
}

///|
/// 将 `agy usage --json` 的输出格式化为可读的 Markdown 额度表格。
fn format_quota_markdown(raw_output : String) -> String {
  let trimmed = raw_output.trim().to_owned()
  if trimmed.length() == 0 {
    return "No quota output returned."
  }
  let parsed : Json = @json.parse(trimmed) catch {
    _ => return "### Account Quota\n\n```text\n\{trimmed}\n```"
  }
  guard parsed is Object(root) else {
    return "### Account Quota\n\n```text\n\{trimmed}\n```"
  }
  guard root.get("command") is Some(Object(cmd)) &&
    cmd.get("data") is Some(Object(data)) &&
    data.get("groups") is Some(Array(groups)) else {
    if root.get("response") is Some(String(resp)) && resp.length() > 0 {
      return "### Account Quota\n\n```text\n\{resp}\n```"
    }
    return "### Account Quota\n\n```text\n\{trimmed}\n```"
  }

  let lines : Array[String] = [
    "### Account Quota", "", "| Model Group | Window | Remaining | Reset (UTC) |",
    "|---|---|---|---|",
  ]
  let group_notes : Array[String] = []

  for g_item in groups {
    guard g_item is Object(group) else { continue }
    let group_name = match group.get("name") {
      Some(String(s)) => s
      _ => "Unknown"
    }
    if group.get("description") is Some(String(desc)) && desc.length() > 0 {
      group_notes.push("- **\{group_name}**: \{desc}")
    }
    guard group.get("buckets") is Some(Array(buckets)) else { continue }
    for b_item in buckets {
      guard b_item is Object(bucket) else { continue }
      let b_name = match bucket.get("name") {
        Some(String(s)) => s
        _ => ""
      }
      let win_raw = match bucket.get("window") {
        Some(String(s)) => s
        _ => ""
      }
      let win = window_label(win_raw, b_name)
      let disabled = match bucket.get("disabled") {
        Some(True) => true
        _ => false
      }
      let remaining_cell = if disabled {
        "*disabled*"
      } else {
        let frac = match bucket.get("remaining_fraction") {
          Some(Number(n, ..)) => n
          _ => 0.0
        }
        let bar = render_progress_bar(frac, width=16)
        let pct = (frac * 100.0 + 0.5).to_int()
        "`\{bar}` **\{pct}%**"
      }
      let reset_cell = match bucket.get("reset_time") {
        Some(String(ts)) if ts.length() > 0 => "`\{ts}`"
        _ => "—"
      }
      lines.push("| \{group_name} | \{win} | \{remaining_cell} | \{reset_cell} |")
    }
  }

  if group_notes.length() > 0 {
    lines.push("")
    for note in group_notes {
      lines.push(note)
    }
  }
  lines.join("\n")
}

///|
async fn AcpBridge::run_quota_command(self : AcpBridge) -> String {
  let run_query = async fn() {
    @process.collect_output(self.command, ["usage", "--json"])
  }
  let timeout_err = AcpStartupError(
    "timed out after 30s waiting for `\{self.command} usage --json`",
  )
  let res : Result[(Int, String, String), Error] = try {
    let (code, stdout_data, stderr_data) = @async.with_timeout(
      30_000,
      error=timeout_err,
      run_query,
    )
    Ok((code, stdout_data.text(), stderr_data.text()))
  } catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      Err(err)
    }
  }
  match res {
    Ok((0, stdout_text, _)) => format_quota_markdown(stdout_text)
    Ok((code, stdout_text, stderr_text)) => {
      let detail = if stderr_text.trim().length() > 0 {
        stderr_text.trim().to_owned()
      } else {
        stdout_text.trim().to_owned()
      }
      "Failed to query quota (`\{self.command} usage --json` exited with code \{code}):\n\n```text\n\{detail}\n```"
    }
    Err(err) =>
      "Failed to query quota (`\{self.command} usage --json`): \{format_bridge_error(err)}"
  }
}
