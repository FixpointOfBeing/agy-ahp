///|
/// 标准 JSON-RPC 2.0 与 AHP 1.2.0 专属错误码常量（对照官方 `types/common/errors.ts`，纯常量零 I/O）。

///|
pub let code_parse_error : Int = -32700

///|
pub let code_invalid_request : Int = -32600

///|
pub let code_method_not_found : Int = -32601

///|
pub let code_invalid_params : Int = -32602

///|
pub let code_internal_error : Int = -32603

///|
pub let code_session_not_found : Int = -32001

///|
pub let code_provider_not_found : Int = -32002

///|
pub let code_session_already_exists : Int = -32003

///|
pub let code_turn_in_progress : Int = -32004

///|
pub let code_unsupported_protocol_version : Int = -32005

///|
pub let code_auth_required : Int = -32007

///|
pub let code_not_found : Int = -32008

///|
pub let code_permission_denied : Int = -32009

///|
pub let code_already_exists : Int = -32010

///|
pub let code_conflict : Int = -32011

///|
pub let code_tcp_connection_open_failed : Int = -32012

///|
pub let code_model_source_unavailable : Int = -32013

///|
pub let code_repository_not_found : Int = -32014

///|
/// AHP 线协议 JSON 反序列化失败错误（供客户端/测试桩将服务端 JSON 解码为强类型结构体时使用）。
#derive(Eq, Debug)
pub(all) suberror AhpDecodeError {
  DecodeError(String)
}
