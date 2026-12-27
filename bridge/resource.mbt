///|
/// 只读工作区路径与文件访问接口（`resourceResolve` / `resourceList` / `resourceRead`），
/// 供 VS Code Agents Window 远程工作区选择器浏览目录与读取文件。

///|
fn hex_nibble(b : Byte) -> Int? {
  if b >= b'0' && b <= b'9' {
    Some(b.to_int() - b'0'.to_int())
  } else if b >= b'a' && b <= b'f' {
    Some(b.to_int() - b'a'.to_int() + 10)
  } else if b >= b'A' && b <= b'F' {
    Some(b.to_int() - b'A'.to_int() + 10)
  } else {
    None
  }
}

///|
/// 解码 URI 路径中的百分号转义（如 `%20` → 空格、`%E4%B8%AD%E6%96%87` → `"中文"`）。
/// 等价于 Rust 的 `percent_decode(raw.as_bytes()).decode_utf8_lossy()`：
/// 先取 UTF-8 字节流，将 `%XX` 还原为原始字节后交给标准库 `@utf8.decode_lossy` 统一解码。
fn percent_decode_path(raw : String) -> String {
  let src = @utf8.encode(raw)
  let out : Array[Byte] = []
  let mut i = 0
  while i < src.length() {
    if src[i] == b'%' && i + 2 < src.length() {
      if hex_nibble(src[i + 1]) is Some(hi) &&
        hex_nibble(src[i + 2]) is Some(lo) {
        out.push(((hi << 4) | lo).to_byte())
        i += 3
        continue
      }
    }
    out.push(src[i])
    i += 1
  }
  @utf8.decode_lossy(Bytes::from_array(out))
}

///|
fn strip_query_and_fragment(raw : String) -> String {
  let without_hash = match raw.find("#") {
    Some(idx) => raw[:idx].to_owned()
    None => raw
  }
  match without_hash.find("?") {
    Some(idx) => without_hash[:idx].to_owned()
    None => without_hash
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
      guard rest.find("/") is Some(slash) else {
        @rpc.invalid_params_error("missing path in file:// URI: \{uri}")
      }
      rest[slash:].to_owned()
    }
  } else if uri.has_prefix("vscode-agent-host://") {
    let rest = strip_query_and_fragment(uri[20:].to_owned())
    guard rest.find("/") is Some(slash) else {
      @rpc.invalid_params_error(
        "missing path in vscode-agent-host:// URI: \{uri}",
      )
    }
    rest[slash:].to_owned()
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
/// 尝试读取文件的 `mtime` 与 `ctime` 并写入返回对象（读取失败时静默跳过，不阻断元数据探测）。
async fn fill_stat_timestamps(
  res : Map[String, Json],
  path : String,
  follow_symlinks : Bool,
) -> Unit {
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
  fill_stat_timestamps(res, path, follow_symlinks)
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

///|
let max_resource_read_bytes : Int64 = 16L * 1024L * 1024L

///|
let base64_alphabet : Array[Char] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  .to_array()

///|
/// 标准 RFC 4648 Base64 编码（用于 `resourceRead` 的 `encoding: "base64"`）。
fn encode_base64(bytes : Bytes) -> String {
  let out = StringBuilder()
  let len = bytes.length()
  let mut i = 0
  while i < len {
    let b0 = bytes[i].to_int()
    let has_b1 = i + 1 < len
    let has_b2 = i + 2 < len
    let b1 = if has_b1 { bytes[i + 1].to_int() } else { 0 }
    let b2 = if has_b2 { bytes[i + 2].to_int() } else { 0 }

    let triple = (b0 << 16) | (b1 << 8) | b2
    out.write_char(base64_alphabet[(triple >> 18) & 0x3F])
    out.write_char(base64_alphabet[(triple >> 12) & 0x3F])
    out.write_char(if has_b1 { base64_alphabet[(triple >> 6) & 0x3F] } else { '=' })
    out.write_char(if has_b2 { base64_alphabet[triple & 0x3F] } else { '=' })
    i += 3
  }
  out.to_string()
}

///|
fn guess_content_type(path : String) -> String {
  let lower = path.to_lower()
  if lower.has_suffix(".json") {
    "application/json"
  } else if lower.has_suffix(".md") {
    "text/markdown"
  } else if lower.has_suffix(".png") {
    "image/png"
  } else if lower.has_suffix(".jpg") || lower.has_suffix(".jpeg") {
    "image/jpeg"
  } else if lower.has_suffix(".svg") {
    "image/svg+xml"
  } else if lower.has_suffix(".txt") ||
    lower.has_suffix(".mbt") ||
    lower.has_suffix(".rs") ||
    lower.has_suffix(".ts") ||
    lower.has_suffix(".js") ||
    lower.has_suffix(".py") ||
    lower.has_suffix(".toml") ||
    lower.has_suffix(".yaml") ||
    lower.has_suffix(".yml") {
    "text/plain"
  } else {
    "application/octet-stream"
  }
}

///|
/// 按客户端请求的编码（或自动探测 UTF-8 / Base64）解码文件字节流。
fn decode_resource_bytes(
  bytes : Bytes,
  requested_encoding : String?,
  uri : String,
) -> (String, String) raise @moonjrpc.Failed {
  match requested_encoding {
    Some("base64") => ("base64", encode_base64(bytes))
    Some("utf-8") => {
      let text = @utf8.decode(bytes) catch {
        _ =>
          @rpc.invalid_params_error(
            "resource is not valid UTF-8; use base64 encoding: \{uri}",
          )
      }
      ("utf-8", text)
    }
    _ => {
      let as_utf8 : String? = try {
        Some(@utf8.decode(bytes))
      } catch {
        _ => None
      }
      match as_utf8 {
        Some(text) => ("utf-8", text)
        None => ("base64", encode_base64(bytes))
      }
    }
  }
}

///|
/// 处理 `resourceRead`：只读读取文件内容，支持 `utf-8` 与 `base64` 编码（单文件上限 16 MiB）。
async fn AhpHost::handle_resource_read(
  _self : AhpHost,
  params : Json?,
) -> Json {
  let obj = require_object(params, "resourceRead")
  require_root_channel(obj)
  let uri = require_string(obj, "uri")
  let requested_encoding : String? = match obj.get("encoding") {
    None | Some(Null) => None
    Some(String("utf-8")) => Some("utf-8")
    Some(String("base64")) => Some("base64")
    Some(_) =>
      @rpc.invalid_params_error("encoding must be 'utf-8' or 'base64'")
  }
  let path = require_file_uri_path(uri)

  let kind : @fs.FileKind = @fs.kind(path, follow_symlink=true) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      @rpc.not_found_error(uri)
    }
  }
  if !(kind is Regular) {
    @rpc.not_found_error(uri)
  }

  let canonical = @fs.realpath(path) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      path
    }
  }
  let size = @fs.file_size(canonical) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      @rpc.not_found_error(uri)
    }
  }
  if size > max_resource_read_bytes {
    @rpc.invalid_params_error("resource exceeds 16 MiB read limit: \{uri}")
  }

  let raw = @fs.read_file(canonical) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      @rpc.permission_denied_error("cannot read resource: \{uri}")
    }
  }
  let (encoding, data) = decode_resource_bytes(
    raw.binary(),
    requested_encoding,
    uri,
  )
  Json::object({
    "data": Json::string(data),
    "encoding": Json::string(encoding),
    "contentType": Json::string(guess_content_type(canonical)),
  })
}
