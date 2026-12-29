///|
/// ACP 模型目录与会话配置项（如 `mode` / `thought_level`）的提取与双向同步。

///|
fn extract_acp_models(
  provider : String,
  sess_res : @acp.NewSessionResult,
) -> (Array[@ahp.SessionModelInfo], String?, String?) {
  let discovered : Array[@ahp.SessionModelInfo] = []
  let mut model_config_id : String? = None
  let mut current_model_id : String? = None

  for opt in sess_res.config_options {
    if opt.category == Some("model") || opt.id == "model" {
      model_config_id = Some(opt.id)
      if opt.current_value.length() > 0 {
        current_model_id = Some(opt.current_value)
      }
      for choice in opt.options {
        discovered.push(@ahp.SessionModelInfo::{
          id: choice.value,
          provider,
          name: choice.name,
          max_context_window: None,
        })
      }
      break
    }
  }

  if discovered.length() == 0 {
    current_model_id = sess_res.current_model_id
    for m in sess_res.models {
      discovered.push(@ahp.SessionModelInfo::{
        id: m.id,
        provider,
        name: m.name,
        max_context_window: None,
      })
    }
  }
  (discovered, model_config_id, current_model_id)
}

///|
fn merge_known_context_windows(
  discovered : Array[@ahp.SessionModelInfo],
  existing : Array[@ahp.SessionModelInfo],
) -> Array[@ahp.SessionModelInfo] {
  let by_id : Map[String, Int64] = Map([])
  for m in existing {
    if m.max_context_window is Some(limit) {
      by_id[m.id] = limit
    }
  }
  discovered.map(m => {
    let limit = match m.max_context_window {
      Some(_) => m.max_context_window
      None => by_id.get(m.id)
    }
    @ahp.SessionModelInfo::{ ..m, max_context_window: limit }
  })
}

///|
async fn AcpBridge::sync_models(
  self : AcpBridge,
  host : @ahp_host.AhpHost,
  sess_res : @acp.NewSessionResult,
) -> (String?, String?) {
  let (discovered, model_config_id, current_model_id) = extract_acp_models(
    self.provider,
    sess_res,
  )
  let merged = merge_known_context_windows(discovered, self.known_models)
  self.known_models = merged
  host.update_agent_models(self.provider, merged)
  (model_config_id, current_model_id)
}

///|
/// 当 ACP `usage_update` 报告了当前模型的上下文窗口大小 `size` 时，回填到 `SessionModelInfo.maxContextWindow`。
async fn AcpBridge::update_model_context_window(
  self : AcpBridge,
  host : @ahp_host.AhpHost,
  model_id : String?,
  context_size : Int64,
) -> Unit {
  if context_size <= 0L || self.known_models.length() == 0 {
    return
  }
  let mut changed = false
  let updated : Array[@ahp.SessionModelInfo] = self.known_models.map(m => {
    let matches = match model_id {
      Some(id) => m.id == id
      None => true
    }
    if matches && m.max_context_window != Some(context_size) {
      changed = true
      @ahp.SessionModelInfo::{ ..m, max_context_window: Some(context_size) }
    } else {
      m
    }
  })
  if changed {
    self.known_models = updated
    host.update_agent_models(self.provider, updated)
  }
}

///|
priv struct EnumChoice {
  value : String
  label : String
  description : String?
}

///|
fn build_enum_property(
  title : String,
  default_value : String?,
  choices : Array[EnumChoice],
) -> Json {
  let values : Array[Json] = []
  let labels : Array[Json] = []
  let descriptions : Array[Json] = []
  let mut has_desc = false

  for c in choices {
    values.push(Json::string(c.value))
    labels.push(Json::string(c.label))
    match c.description {
      Some(d) if d.length() > 0 => {
        has_desc = true
        descriptions.push(Json::string(d))
      }
      _ => descriptions.push(Json::string(""))
    }
  }

  let prop : Map[String, Json] = Map([
    ("type", Json::string("string")),
    ("title", Json::string(title)),
    ("enum", Json::array(values)),
    ("enumLabels", Json::array(labels)),
    ("sessionMutable", Json::boolean(true)),
    ("chatMutable", Json::boolean(true)),
  ])
  if default_value is Some(def) && def.length() > 0 {
    prop["default"] = Json::string(def)
  }
  if has_desc {
    prop["enumDescriptions"] = Json::array(descriptions)
  }
  Json::object(prop)
}

///|
fn AcpBridge::sync_config(
  _self : AcpBridge,
  host : @ahp_host.AhpHost,
  sess_res : @acp.NewSessionResult,
) -> (Set[String], Bool) {
  let props : Map[String, Json] = Map([])
  let defaults : Map[String, Json] = Map([])
  let option_ids : Set[String] = Set([])
  let mut mode_uses_legacy = false

  for opt in sess_res.config_options {
    if opt.category == Some("model") ||
      opt.id == "model" ||
      opt.options.length() == 0 {
      continue
    }
    let choices : Array[EnumChoice] = opt.options.map(c => EnumChoice::{
      value: c.value,
      label: c.name,
      description: c.description,
    })
    let def_val : String? = if opt.current_value.length() > 0 {
      defaults[opt.id] = Json::string(opt.current_value)
      Some(opt.current_value)
    } else {
      None
    }
    props[opt.id] = build_enum_property(opt.name, def_val, choices)
    option_ids.insert(opt.id)
  }

  if !option_ids.contains("mode") && sess_res.modes.length() > 0 {
    mode_uses_legacy = true
    let choices : Array[EnumChoice] = sess_res.modes.map(m => EnumChoice::{
      value: m.id,
      label: m.name,
      description: m.description,
    })
    if sess_res.current_mode_id is Some(cur) && cur.length() > 0 {
      defaults["mode"] = Json::string(cur)
    }
    props["mode"] = build_enum_property(
      "Mode",
      sess_res.current_mode_id,
      choices,
    )
    option_ids.insert("mode")
  }

  if props.length() > 0 {
    let schema = Json::object({
      "type": Json::string("object"),
      "properties": Json::object(props),
    })
    host.set_session_config_schema(schema, defaults)
  }
  (option_ids, mode_uses_legacy)
}

///|
/// 处理 ACP 运行期主动推送的 `config_option_update`：同步模型列表、配置 Schema 及当前会话配置值到客户端。
async fn AcpBridge::sync_config_options_update(
  self : AcpBridge,
  host : @ahp_host.AhpHost,
  acp_sess : AcpChatSession,
  chat_uri : String,
  opts : Array[@acp.ConfigOption],
) -> Unit {
  let discovered_models : Array[@ahp.SessionModelInfo] = []
  let props : Map[String, Json] = Map([])
  let defaults : Map[String, Json] = Map([])
  let changed_values : Map[String, Json] = Map([])

  for opt in opts {
    if opt.category == Some("model") || opt.id == "model" {
      acp_sess.model_config_id = Some(opt.id)
      if opt.current_value.length() > 0 {
        acp_sess.current_model_id = Some(opt.current_value)
      }
      for choice in opt.options {
        discovered_models.push(@ahp.SessionModelInfo::{
          id: choice.value,
          provider: self.provider,
          name: choice.name,
          max_context_window: None,
        })
      }
      continue
    }

    if opt.current_value.length() > 0 {
      changed_values[opt.id] = Json::string(opt.current_value)
      defaults[opt.id] = Json::string(opt.current_value)
    }
    if opt.options.length() > 0 {
      let choices : Array[EnumChoice] = opt.options.map(c => EnumChoice::{
        value: c.value,
        label: c.name,
        description: c.description,
      })
      let def_val : String? = if opt.current_value.length() > 0 {
        Some(opt.current_value)
      } else {
        None
      }
      props[opt.id] = build_enum_property(opt.name, def_val, choices)
      acp_sess.config_option_ids.insert(opt.id)
    }
  }

  if discovered_models.length() > 0 {
    let merged = merge_known_context_windows(
      discovered_models,
      self.known_models,
    )
    self.known_models = merged
    host.update_agent_models(self.provider, merged)
  }
  if props.length() > 0 {
    let schema = Json::object({
      "type": Json::string("object"),
      "properties": Json::object(props),
    })
    host.set_session_config_schema(schema, defaults)
  }
  if changed_values.length() > 0 {
    host.notify_session_config_changed(chat_uri, Json::object(changed_values))
  }
}

///|
async fn AcpBridge::apply_config_updates(
  self : AcpBridge,
  host : @ahp_host.AhpHost,
  acp_sess : AcpChatSession,
  cfg_obj : Map[String, Json],
  skip_defaults~ : Bool = false,
) -> Unit {
  let defaults = host.session_config_defaults()
  for key, val_json in cfg_obj {
    if !acp_sess.config_option_ids.contains(key) {
      continue
    }
    guard val_json is String(val) && val.length() > 0 else { continue }
    if skip_defaults && defaults.get(key) == Some(val_json) {
      continue
    }
    if key == "mode" && acp_sess.mode_uses_legacy {
      acp_sess.client.set_mode(acp_sess.acp_session_id, val) catch {
        err => {
          if @async.is_being_cancelled() {
            raise err
          }
          self.log("[acp] set_mode(\{val}) failed: \{format_bridge_error(err)}")
        }
      }
    } else {
      let _ = acp_sess.client.set_config_option(
        acp_sess.acp_session_id,
        key,
        val,
      ) catch {
        err => {
          if @async.is_being_cancelled() {
            raise err
          }
          self.log(
            "[acp] set_config_option(\{key}=\{val}) failed: \{format_bridge_error(err)}",
          )
          []
        }
      }
    }
  }
}

///|
async fn AcpBridge::switch_model_if_needed(
  self : AcpBridge,
  acp_sess : AcpChatSession,
  requested_model : String?,
) -> Unit {
  guard requested_model is Some(model_id) else { return }
  if model_id == "default" || Some(model_id) == acp_sess.current_model_id {
    return
  }

  let switched : Bool = try {
    match acp_sess.model_config_id {
      Some(cfg_id) => {
        let _ = acp_sess.client.set_config_option(
          acp_sess.acp_session_id,
          cfg_id,
          model_id,
        )
      }
      None => acp_sess.client.set_model(acp_sess.acp_session_id, model_id)
    }
    true
  } catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      self.log(
        "[acp] model switch to '\{model_id}' failed: \{format_bridge_error(err)}",
      )
      false
    }
  }

  if switched {
    acp_sess.current_model_id = Some(model_id)
  }
}
