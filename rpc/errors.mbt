///|
/// Standard JSON-RPC 2.0 error codes
/// https://github.com/microsoft/agent-host-protocol/blob/main/types/common/errors.ts
pub let parse_error : Int32 = -32700

///|
pub let invalid_request : Int32 = -32600

///|
pub let method_not_found : Int32 = -32601

///|
pub let invalid_params : Int32 = -32602

///|
pub let internal_error : Int32 = -32603

///|
/// AHP application-specific JSON-RPC error codes (-32001 .. -32014).
pub let session_not_found : Int32 = -32001

///|
pub let provider_not_found : Int32 = -32002

///|
pub let session_already_exists : Int32 = -32003

///|
pub let turn_in_progress : Int32 = -32004

///|
pub let unsupported_protocol_version : Int32 = -32005

///|
pub let auth_required : Int32 = -32007

///|
pub let not_found : Int32 = -32008

///|
pub let permission_denied : Int32 = -32009

///|
pub let already_exists : Int32 = -32010

///|
pub let conflict : Int32 = -32011

///|
pub let tcp_connection_open_failed : Int32 = -32012

///|
pub let model_source_unavailable : Int32 = -32013

///|
pub let repository_not_found : Int32 = -32014

///|
/// Raise a structured JSON-RPC error response from inside a handler.
/// Returns generic `T` (like Rust's `!` never type) because it always raises.
pub fn[T] rpc_error(
  code : Int32,
  message : String,
  data? : Json,
) -> T raise @moonjrpc.Failed {
  @moonjrpc.fail(code, message, data?)
}

///|
/// Raise JSON-RPC InvalidParams (-32602).
pub fn[T] invalid_params_error(
  message : String,
  data? : Json,
) -> T raise @moonjrpc.Failed {
  @moonjrpc.fail(invalid_params, message, data?)
}

///|
/// Raise JSON-RPC MethodNotFound (-32601).
pub fn[T] method_not_found_error(meth : String) -> T raise @moonjrpc.Failed {
  @moonjrpc.fail(method_not_found, "method not found: \{meth}")
}

///|
/// Raise AHP SessionNotFound (-32001).
pub fn[T] session_not_found_error(uri : String) -> T raise @moonjrpc.Failed {
  @moonjrpc.fail(session_not_found, "session not found: \{uri}")
}

///|
/// Raise AHP ProviderNotFound (-32002).
pub fn[T] provider_not_found_error(
  provider : String,
) -> T raise @moonjrpc.Failed {
  @moonjrpc.fail(provider_not_found, "provider not found: \{provider}")
}

///|
/// Raise AHP UnsupportedProtocolVersion (-32005) with the mandatory
/// `{ "supportedVersions": [...] }` data payload.
pub fn[T] unsupported_protocol_version_error(
  supported_versions : Array[String],
) -> T raise @moonjrpc.Failed {
  let versions : Array[Json] = supported_versions.map(v => Json::string(v))
  let payload = Json::object({ "supportedVersions": Json::array(versions) })
  @moonjrpc.fail(
    unsupported_protocol_version,
    "no mutually supported protocol version",
    data=payload,
  )
}

///|
/// Raise AHP NotFound (-32008).
pub fn[T] not_found_error(uri : String) -> T raise @moonjrpc.Failed {
  @moonjrpc.fail(not_found, "resource not found: \{uri}")
}

///|
/// Raise AHP PermissionDenied (-32009).
pub fn[T] permission_denied_error(message : String) -> T raise @moonjrpc.Failed {
  @moonjrpc.fail(permission_denied, message)
}
