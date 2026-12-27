///|
/// 当前实现的 AHP 协议版本。
pub let protocol_version : String = "1.2.0"

///|
/// 本服务端支持协商的 AHP 协议版本（与官方 registry.ts 一致，按优先级降序排列）。
pub let supported_protocol_versions : Array[String] = [
  "1.2.0", "1.1.0", "1.0.0", "0.9.0",
]

///|
/// 根频道固定 URI。
pub let root_channel : String = "ahp-root://"

///|
/// 解析后的三段式 SemVer（不含预发布后缀或构建元数据）。
#derive(Eq, Debug)
pub(all) struct SemVer {
  major : Int64
  minor : Int64
  patch : Int64
}

///|
/// 客户端传入了格式非法的协议版本号（对应 JSON-RPC InvalidParams -32602）。
#derive(Eq, Debug)
pub suberror InvalidProtocolVersion {
  InvalidProtocolVersion(String)
}

///|
/// 解析单个非负十进制整数段：
/// - 必须非空
/// - 除 `"0"` 本身外禁止前导零（例如 `"01"` 非法）
/// - 只允许 ASCII 数字 `'0'..'9'`
fn parse_semver_part(
  part : StringView,
  raw : String,
) -> Int64 raise InvalidProtocolVersion {
  if part.length() == 0 {
    raise InvalidProtocolVersion(raw)
  }
  let mut value : Int64 = 0
  let mut idx = 0
  for ch in part {
    if ch < '0' || ch > '9' {
      raise InvalidProtocolVersion(raw)
    }
    if idx == 0 && ch == '0' && part.length() > 1 {
      raise InvalidProtocolVersion(raw)
    }
    value = value * 10 + (ch.to_int() - '0'.to_int()).to_int64()
    idx += 1
  }
  value
}

///|
/// 严格解析 `MAJOR.MINOR.PATCH` 版本号（禁止空格、前导零、`-beta`、`+build` 等）。
pub fn parse_semver(version : String) -> SemVer raise InvalidProtocolVersion {
  let parts : Array[StringView] = version.split(".").collect()
  if parts.length() != 3 {
    raise InvalidProtocolVersion(version)
  }
  SemVer::{
    major: parse_semver_part(parts[0], version),
    minor: parse_semver_part(parts[1], version),
    patch: parse_semver_part(parts[2], version),
  }
}

///|
/// 比较两个 SemVer：小于返回 -1，相等返回 0，大于返回 1。
pub fn compare_semver(a : SemVer, b : SemVer) -> Int {
  if a.major != b.major {
    if a.major < b.major { -1 } else { 1 }
  } else if a.minor != b.minor {
    if a.minor < b.minor { -1 } else { 1 }
  } else if a.patch != b.patch {
    if a.patch < b.patch { -1 } else { 1 }
  } else {
    0
  }
}

///|
/// 判断客户端声明的版本 `offered` 是否落在服务端基线 `baseline` 的 caret (`^`) 兼容范围内：
/// - `^1.2.0`（`major > 0`）：同主版本且 `offered >= baseline`
/// - `^0.9.0`（`major == 0, minor > 0`）：同主/次版本且 `offered >= baseline`
/// - `^0.0.x`（`major == 0, minor == 0`）：三个段完全相等
fn is_caret_compatible(offered : SemVer, baseline : SemVer) -> Bool {
  if compare_semver(offered, baseline) < 0 {
    return false
  }
  if baseline.major > 0 {
    offered.major == baseline.major
  } else if baseline.minor > 0 {
    offered.major == 0 && offered.minor == baseline.minor
  } else {
    offered == baseline
  }
}

///|
/// 按 AHP 官方规范协商协议版本：
/// - 校验 `offered` 中的每一个版本字符串，任意一项格式非法均抛出 `InvalidProtocolVersion`；
/// - 在满足任意 `supported_protocol_versions` caret 兼容范围的候选中，选择最高的 SemVer；
/// - 无匹配项返回 `None`（调用方应返回 `-32005 UnsupportedProtocolVersion`）。
pub fn negotiate_protocol_version(
  offered : Array[String],
) -> String? raise InvalidProtocolVersion {
  let baselines : Array[SemVer] = []
  for base in supported_protocol_versions {
    baselines.push(parse_semver(base))
  }

  let mut selected : (String, SemVer)? = None
  for raw in offered {
    let ver = parse_semver(raw)
    let mut compatible = false
    for base in baselines {
      if is_caret_compatible(ver, base) {
        compatible = true
        break
      }
    }
    if compatible {
      match selected {
        None => selected = Some((raw, ver))
        Some((_, best)) =>
          if compare_semver(ver, best) > 0 {
            selected = Some((raw, ver))
          }
      }
    }
  }

  match selected {
    Some((raw, _)) => Some(raw)
    None => None
  }
}
