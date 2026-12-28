///|
/// 只读工作区路径与文件访问接口（`resourceResolve` / `resourceList` / `resourceRead`）。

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
/// 解码 URI 路径中的百分号转义（同时支持 `%20` 空格与 `%E4%B8%AD%E6%96%87` 多字节 UTF-8 路径）。
pub fn percent_decode_path(raw : String) -> String {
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

fn is_ascii_letter(u : UInt16) -> Bool {
  (u >= 'a'.to_int().to_uint16() && u <= 'z'.to_int().to_uint16()) ||
  (u >= 'A'.to_int().to_uint16() && u <= 'Z'.to_int().to_uint16())
}

///|
/// 将本地路径转换为标准 `file://` URI（同时兼容 POSIX `/home/...` 与 Windows `C:\Users\...`）。
pub fn path_to_file_uri(path : String) -> String {
  let normalized = path.replace_all(old="\\", new="/")
  if normalized.has_prefix("/") {
    "file://\{normalized}"
  } else {
    "file:///\{normalized}"
  }
}

///|
/// 将 AHP 资源 URI 解析为本地文件路径，兼容：
/// - `file:///path/to/dir`、`file://localhost/path/to/dir` 与 Windows `file:///C:/Users/...`
/// - VS Code 远程工作区包装格式 `vscode-agent-host://<authority>/path/to/dir?...`
pub fn require_file_uri_path(uri : String) -> String raise @moonjrpc.Failed {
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

  let decoded = percent_decode_path(raw_path)
  // Windows file:///C:/... 去掉驱动器盘符前的多余斜杠，还原为 C:/...
  let path = if decoded.length() >= 3 &&
    decoded[0] == '/' &&
    is_ascii_letter(decoded[1]) &&
    decoded[2] == ':' {
    decoded[1:].to_owned()
  } else {
    decoded
  }
  if path.length() == 0 {
    @rpc.invalid_params_error("empty file path in URI: \{uri}")
  }
  path
}

///|
/// 尝试将文件 URI 转换为本地路径；若不是文件 URI 则原样返回。
pub fn file_uri_to_path(uri : String) -> String {
  require_file_uri_path(uri) catch {
    _ => uri
  }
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
/// 规范化路径用于边界比较：统一斜杠方向并去掉末尾多余斜杠（保留根目录 `"/"`）。
fn normalize_boundary_path(path : String) -> String {
  let mut norm = path.replace_all(old="\\", new="/")
  while norm.length() > 1 && norm.has_suffix("/") {
    norm = norm[:norm.length() - 1].to_owned()
  }
  norm
}

///|
/// 判断规范化后的目标路径是否位于指定根目录之内（防止 `/home/a-evil` 伪匹配 `/home/a`）。
pub fn is_path_within_root(
  canonical_path : String,
  canonical_root : String,
) -> Bool {
  let p = normalize_boundary_path(canonical_path)
  let r = normalize_boundary_path(canonical_root)
  if r.length() == 0 {
    return false
  }
  if r == "/" {
    return p.has_prefix("/")
  }
  p == r || p.has_prefix("\{r}/")
}

///|
/// 解析符号链接并校验目标路径必须位于 `self.allowed_roots` 之内；
/// 路径不存在返回 `-32008 NotFound`，越界或符号链接逃逸返回 `-32009 PermissionDenied`。
async fn AhpHost::require_allowed_realpath(
  self : AhpHost,
  path : String,
  uri : String,
) -> String {
  let canonical = @fs.realpath(path) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      @rpc.not_found_error(uri)
    }
  }
  for raw_root in self.allowed_roots {
    let canonical_root = @fs.realpath(raw_root) catch {
      err => {
        if @async.is_being_cancelled() {
          raise err
        }
        raw_root
      }
    }
    if is_path_within_root(canonical, canonical_root) {
      return canonical
    }
  }
  @rpc.permission_denied_error("path is outside allowed workspace roots: \{uri}")
}

///|
async fn AhpHost::handle_resource_resolve(
  self : AhpHost,
  params : Json?,
) -> Json {
  let obj = require_object(params, "resourceResolve")
  require_root_channel(obj)
  let uri = require_string(obj, "uri")
  let path = require_file_uri_path(uri)
  let follow_symlinks = !(obj.get("followSymlinks") is Some(False))
  let canonical = self.require_allowed_realpath(path, uri)

  let kind : @fs.FileKind = @fs.kind(path, follow_symlink=follow_symlinks) catch {
    err => {
      if @async.is_being_cancelled() {
        raise err
      }
      @rpc.not_found_error(uri)
    }
  }
  let reported_path = if follow_symlinks { canonical } else { path }

  let res : Map[String, Json] = {
    "uri": Json::string(path_to_file_uri(reported_path)),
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
async fn AhpHost::handle_resource_list(
  self : AhpHost,
  params : Json?,
) -> Json {
  let obj = require_object(params, "resourceList")
  require_root_channel(obj)
  let uri = require_string(obj, "uri")
  let path = require_file_uri_path(uri)
  let canonical = self.require_allowed_realpath(path, uri)

  let kind : @fs.FileKind = @fs.kind(canonical, follow_symlink=true) catch {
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

  let dir = @fs.opendir(canonical) catch {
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
pub fn encode_base64(bytes : Bytes) -> String {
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
    out.write_char(
      if has_b1 {
        base64_alphabet[(triple >> 6) & 0x3F]
      } else {
        '='
      },
    )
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
async fn AhpHost::handle_resource_read(
  self : AhpHost,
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
  let canonical = self.require_allowed_realpath(path, uri)

  let kind : @fs.FileKind = @fs.kind(canonical, follow_symlink=true) catch {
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
