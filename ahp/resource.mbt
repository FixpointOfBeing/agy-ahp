///|
/// 工作区资源与会话配置查询命令的强类型数据结构（对应 `resourceResolve` / `resourceList` / `resourceRead` / `resolveSessionConfig`）。

///|
/// `resourceResolve` 返回的路径元数据。
#derive(Eq, Debug)
pub(all) struct ResourceMetadata {
  uri : String
  resource_type : String
  size : Int64?
  mtime : String?
  ctime : String?
}

///|
pub fn ResourceMetadata::to_json(self : ResourceMetadata) -> Json {
  let obj : Map[String, Json] = {
    "uri": Json::string(self.uri),
    "type": Json::string(self.resource_type),
  }
  if self.size is Some(sz) {
    obj["size"] = Json::number(sz.to_double())
  }
  if self.mtime is Some(mt) {
    obj["mtime"] = Json::string(mt)
  }
  if self.ctime is Some(ct) {
    obj["ctime"] = Json::string(ct)
  }
  Json::object(obj)
}

///|
/// `resourceList` 返回的单个目录项。
#derive(Eq, Debug)
pub(all) struct DirectoryEntry {
  name : String
  entry_type : String
}

///|
pub fn DirectoryEntry::to_json(self : DirectoryEntry) -> Json {
  Json::object({
    "name": Json::string(self.name),
    "type": Json::string(self.entry_type),
  })
}

///|
/// `resourceRead` 返回的文件内容。
#derive(Eq, Debug)
pub(all) struct ResourceContent {
  data : String
  encoding : String
  content_type : String
}

///|
pub fn ResourceContent::to_json(self : ResourceContent) -> Json {
  Json::object({
    "data": Json::string(self.data),
    "encoding": Json::string(self.encoding),
    "contentType": Json::string(self.content_type),
  })
}

///|
/// `resolveSessionConfig` 返回的配置 Schema 与合并值。
#derive(Eq, Debug)
pub(all) struct ResolvedSessionConfig {
  schema : Json
  values : Json
}

///|
pub fn ResolvedSessionConfig::to_json(self : ResolvedSessionConfig) -> Json {
  Json::object({ "schema": self.schema, "values": self.values })
}
