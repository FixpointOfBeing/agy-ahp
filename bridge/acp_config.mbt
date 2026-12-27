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

  // 优先读取现代 configOptions 中 category == "model" 的选项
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
        })
      }
      break
    }
  }

  // 回退兼容仅返回旧式 models.availableModels 的 ACP Agent
  if discovered.length() == 0 {
    current_model_id = sess_res.current_model_id
    for m in sess_res.models {
      discovered.push(@ahp.SessionModelInfo::{ id: m.id, provider, name: m.name })
    }
  }
  (discovered, model_config_id, current_model_id)
}

///|
/// 从 ACP `session/new` 结果同步模型列表，若发生变更则广播 `root/agentsChanged` 刷新 VS Code 模型选择器。
async fn AhpHost::sync_models_from_acp(
  self : AhpHost,
  provider : String,
  sess_res : @acp.NewSessionResult,
) -> (String?, String?) {
  let (discovered, model_config_id, current_model_id) = extract_acp_models(
    provider, sess_res,
  )
  if discovered.length() == 0 {
    return (model_config_id, current_model_id)
  }

  let next_agents = self.root_state.agents.copy()
  let mut changed = false
  for i = 0; i < next_agents.length(); i = i + 1 {
    let agent = next_agents[i]
    if agent.provider == provider && agent.models != discovered {
      next_agents[i] = @ahp.AgentInfo::{ ..agent, models: discovered }
      changed = true
      break
    }
  }
  if changed {
    self.apply_and_broadcast_action(
      @ahp.root_channel,
      @ahp.action_root_agents_changed(next_agents),
    )
  }
  (model_config_id, current_model_id)
}

///|
priv struct EnumChoice {
  value : String
  label : String
  description : String?
}

///|
/// 将一组枚举选项统一编码为 AHP `SessionConfigPropertySchema` JSON 对象。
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
/// 从 ACP `session/new` 返回的非模型 `configOptions`（如 `mode`、`thought_level`）或旧式 `modes`
/// 构建 AHP `SessionConfigSchema` 与默认值，供 `resolveSessionConfig` 和 `SessionState.config` 暴露给 VS Code。
fn AhpHost::sync_config_from_acp(
  self : AhpHost,
  sess_res : @acp.NewSessionResult,
) -> (Set[String], Bool) {
  let props : Map[String, Json] = Map([])
  let defaults : Map[String, Json] = Map([])
  let option_ids : Set[String] = Set([])
  let mut mode_uses_legacy = false

  for opt in sess_res.config_options {
    // 模型列表已由 root/agentsChanged 走原生选择器，不重复放进 config 表单
    if opt.category == Some("model") || opt.id == "model" || opt.options.length() == 0 {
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

  // 回退兼容仅返回旧式 `modes.availableModes` 的 ACP Agent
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
    self.session_config_schema = Json::object({
      "type": Json::string("object"),
      "properties": Json::object(props),
    })
    self.session_config_defaults = defaults
  }
  (option_ids, mode_uses_legacy)
}

///|
/// 将客户端提交的会话配置变更转发到 ACP（仅转发 ACP 声明过的配置键，忽略 VS Code 内部键如 `sensitiveEditLocations`）。
async fn AhpHost::apply_acp_config_updates(
  self : AhpHost,
  acp_sess : AcpChatSession,
  cfg_obj : Map[String, Json],
  skip_defaults~ : Bool = false,
) -> Unit {
  for key, val_json in cfg_obj {
    if !acp_sess.config_option_ids.contains(key) {
      continue
    }
    guard val_json is String(val) && val.length() > 0 else { continue }
    if skip_defaults && self.session_config_defaults.get(key) == Some(val_json) {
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
/// 仅当用户显式选择了与当前不同的模型时才向 ACP 发送切换请求，避免首轮对话多一次多余 RTT。
async fn AhpHost::switch_acp_model_if_needed(
  self : AhpHost,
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
