///|
fn pad2(n : Int64) -> String {
  if n < 10 {
    "0\{n}"
  } else {
    "\{n}"
  }
}

///|
fn pad3(n : Int64) -> String {
  if n < 10 {
    "00\{n}"
  } else if n < 100 {
    "0\{n}"
  } else {
    "\{n}"
  }
}

///|
fn pad4(n : Int64) -> String {
  if n < 10 {
    "000\{n}"
  } else if n < 100 {
    "00\{n}"
  } else if n < 1000 {
    "0\{n}"
  } else {
    "\{n}"
  }
}

///|
/// 将 Unix 毫秒时间戳格式化为 UTC ISO-8601 字符串（如 `"2026-12-27T13:15:42.123Z"`）。
/// 使用 Howard Hinnant 的 civil-from-days 算法，纯计算无 FFI 依赖。
pub fn format_iso8601_utc(epoch_ms : Int64) -> String {
  let clamped = if epoch_ms < 0 { 0L } else { epoch_ms }
  let total_secs = clamped / 1000L
  let ms = clamped % 1000L

  let days = total_secs / 86400L
  let secs_of_day = total_secs % 86400L
  let hour = secs_of_day / 3600L
  let minute = (secs_of_day % 3600L) / 60L
  let second = secs_of_day % 60L

  // Howard Hinnant civil_from_days 算法：将自 1970-01-01 起的天数转换为公历年月日。
  // 以 0000-03-01 为纪元起点（把闰日 2 月 29 日放到每年末尾，每 400 年一个完整闰年周期 = 146097 天）：
  // - era：第几个 400 年周期
  // - doe (day of era)：当前 400 年周期内的第几天 [0, 146096]
  // - yoe (year of era)：当前 400 年周期内的第几年 [0, 399]
  // - doy (day of year)：自当年 3 月 1 日起的第几天 [0, 365]
  // - mp (month prime)：以 3 月为 0 的月份索引 [0, 11]
  let z = days + 719468L
  let era = z / 146097L
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let y = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let day = doy - (153L * mp + 2L) / 5L + 1L
  let month = if mp < 10L { mp + 3L } else { mp - 9L }
  let year = if month <= 2L { y + 1L } else { y }

  "\{pad4(year)}-\{pad2(month)}-\{pad2(day)}T\{pad2(hour)}:\{pad2(minute)}:\{pad2(second)}.\{pad3(ms)}Z"
}
