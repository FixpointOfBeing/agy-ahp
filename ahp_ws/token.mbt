///|
/// 跨平台安全随机访问令牌生成与 URL 拼接工具。

///|
#borrow(buf)
extern "C" fn fill_random_bytes_ffi(buf : FixedArray[Byte], len : Int) -> Int = "agy_ahp_fill_random_bytes"

///|
let base64url_alphabet : Array[Char] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
  .to_array()

///|
/// 将长度可被 3 整除的随机字节编码为无填充 URL-safe Base64 字符串。
fn encode_base64url_unpadded(bytes : FixedArray[Byte]) -> String {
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
    out.write_char(base64url_alphabet[(triple >> 18) & 0x3F])
    out.write_char(base64url_alphabet[(triple >> 12) & 0x3F])
    if has_b1 {
      out.write_char(base64url_alphabet[(triple >> 6) & 0x3F])
    }
    if has_b2 {
      out.write_char(base64url_alphabet[triple & 0x3F])
    }
    i += 3
  }
  out.to_string()
}

///|
/// 使用操作系统密码学安全随机源生成 24 字节（192 bit）URL-safe 随机令牌（固定 32 字符）。
pub fn generate_auth_token() -> String {
  let raw = FixedArray::make(24, b'\x00')
  if fill_random_bytes_ffi(raw, 24) == 0 {
    abort("failed to generate random auth token from OS CSPRNG")
  }
  encode_base64url_unpadded(raw)
}

///|
/// 将访问令牌以 `?token=<token>`（或已有查询参数时 `&token=<token>`）拼到 URL 上。
pub fn append_token_to_url(url : String, token : String) -> String {
  if url.contains("?") {
    "\{url}&token=\{token}"
  } else {
    "\{url}?token=\{token}"
  }
}
