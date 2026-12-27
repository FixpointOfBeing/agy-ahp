///|
/// 只读目录/路径探查接口（`resourceResolve` / `resourceList`），
/// 供 VS Code Agents Window 远程工作区文件夹选择器浏览与校验路径。

///|
fn hex_nibble(ch : Char) -> Int? {
  if ch >= '0' && ch <= '9' {
    Some(ch.to_int() - '0'.to_int())
  } else if ch >= 'a' && ch <= 'f' {
    Some(ch.to_int() - 'a'.to_int() + 10)
  } else if ch >= 'A' && ch <= 'F' {
    Some(ch.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
/// 解码 `file://` URI 中的百分号转义（例如 `%20` → 空格），保持普通 UTF-8 字符原样。
fn percent_decode_path(raw : String) -> String {
  let chars : Array[Char] = raw.to_array()
  let out = StringBuilder()
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '%' && i + 2 < chars.length() {
      match (hex_nibble(chars[i + 1]), hex_nibble(chars[i + 2])) {
        (Some(hi), Some(lo)) => {
          let code = (hi << 4) | lo
          out.write_char(code.unsafe_to_char())
          i += 3
          continue
        }
        _ => ()
      }
    }
    out.write_char(chars[i])
    i += 1
  }
  out.to_string()
}

///|
fn strip_query_and_fragment(raw : String) -> String {
  let no_hash = match raw.find("#") {
    Some(idx) => raw[:idx].to_owned()
    None => raw
  }
  match no_hash.find("?") {
    Some(idx) => no_hash[:idx].to_owned()
    None => no_hash
  }
}

///|
/// 将 AHP 资源 URI 解析为本地文件路径，兼容：
/// - `file:///path/to/dir` 与 `file://localhost/path/to/dir`
/// - VS Code 远程工作区包装格式 `vscode-agent-host://<authority>/path/to/dir?...`
fn require_file_uri_path(uri : String) -> String raise @moonjrpc.Failed {
  let raw_path : String = if uri.has_prefix("file://") {
    let rest = strip_query_and_fragment(uri[7:].to_owned())
    if rest.has_prefix("/") {
      rest
    } else {
      match rest.find("/") {
        Some(slash) => rest[slash:].to_owned()
        None =>
          @rpc.invalid_params_error("missing path in file:// URI: \{uri}")
      }
    }
  } else if uri.has_prefix("vscode-agent-host://") {
    let rest = strip_query_and_fragment(uri[20:].to_owned())
    match rest.find("/") {
      Some(slash) => rest[slash:].to_owned()
      None =>
        @rpc.invalid_params_error(
          "missing path in vscode-agent-host:// URI: \{uri}",
        )
    }
  } else {
    @rpc.invalid_params_error("unsupported resource URI scheme: \{uri}")
  }
  let path = percent_decode_path(raw_path)
  if path.length() == 0 {
    @rpc.invalid_params_error("empty file path in URI: \{uri}")
  }
  path
}

///|
fn file_kind_to_resource_type(kind : @fs.FileKind) -> String {
  match kind {
    Directory => "directory"
    SymLink => "symlink"
    _ => "file"
  }
}

///|
fn timestamp_pair_to_iso(pair : (Int64, Int32)) -> String {
  let (secs, nanos) = pair
  let ms = secs * 1000L + (nanos / 1_000_000).to_int64()
  @ahp.format_iso8601_utc(ms)
}

///|
/// 处理 `resourceResolve`：校验本地路径是否存在并返回类型、规范路径与时间戳。
async fn AhpHost::handle_resource_resolve(
  _self : AhpHost,
  params : Json?,
) -> Json {
  let obj = require_object(params, "resourceResolve")
  require_root_channel(obj)
  let uri = require_string(obj, "uri")
  let path = require_file_uri_path(uri)
  let follow_symlinks = !(obj.get("followSymlinks") is Some(False))

  let kind : @fs.FileKind = @fs.kind(path, follow_symlink=follow_symlinks) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      @rpc.not_found_error(uri)
    }
  }
  let canonical = if follow_symlinks {
    @fs.realpath(path) catch {
      err => {
        if @async.is_being_cancelled() {
          raise err
        }
        path
      }
    }
  } else {
    path
  }

  let res : Map[String, Json] = {
    "uri": Json::string("file://\{canonical}"),
    "type": Json::string(file_kind_to_resource_type(kind)),
  }
  if !(kind is Directory) {
    let size = @fs.file_size(canonical) catch {
      err => {
        if @async.is_being_cancelled() {
          raise err
        }
        0L
      }
    }
    res["size"] = Json::number(size.to_double())
  }
  let mtime : (Int64, Int32)? = try {
    Some(@fs.mtime(path, follow_symlink=follow_symlinks))
  } catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      None
    }
  }
  if mtime is Some(t) {
    res["mtime"] = Json::string(timestamp_pair_to_iso(t))
  }
  let ctime : (Int64, Int32)? = try {
    Some(@fs.ctime(path, follow_symlink=follow_symlinks))
  } catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      None
    }
  }
  if ctime is Some(t) {
    res["ctime"] = Json::string(timestamp_pair_to_iso(t))
  }
  Json::object(res)
}

///|
/// 处理 `resourceList`：列出目标目录下的子项（文件与目录），按名称排序返回。
async fn AhpHost::handle_resource_list(
  _self : AhpHost,
  params : Json?,
) -> Json {
  let obj = require_object(params, "resourceList")
  require_root_channel(obj)
  let uri = require_string(obj, "uri")
  let path = require_file_uri_path(uri)

  let kind : @fs.FileKind = @fs.kind(path, follow_symlink=true) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      @rpc.not_found_error(uri)
    }
  }
  if !(kind is Directory) {
    @rpc.not_found_error(uri)
  }

  let dir = @fs.opendir(path) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      @rpc.permission_denied_error("cannot open directory: \{uri}")
    }
  }
  defer dir.close()

  let items : Array[(String, String)] = []
  while dir.next(include_hidden=true, include_special=false) is Some(entry) {
    let entry_type = if entry.is_dir { "directory" } else { "file" }
    items.push((entry.name, entry_type))
  }
  items.sort_by(fn(a, b) { a.0.compare(b.0) })

  let entries : Array[Json] = items.map(item => {
    Json::object({
      "name": Json::string(item.0),
      "type": Json::string(item.1),
    })
  })
  Json::object({ "entries": Json::array(entries) })
}
