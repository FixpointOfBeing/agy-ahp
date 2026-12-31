/*
 * Cross-platform CSPRNG helper for generating AHP WebSocket auth tokens.
 */

#ifdef _WIN32

#include <stdint.h>
#include <windows.h>
#include <bcrypt.h>
#include <moonbit.h>

#pragma comment(lib, "Bcrypt.lib")

MOONBIT_FFI_EXPORT
int32_t agy_ahp_fill_random_bytes(uint8_t *buf, int32_t len) {
  if (len <= 0) {
    return 1;
  }
  return BCryptGenRandom(
             NULL,
             buf,
             (ULONG)len,
             BCRYPT_USE_SYSTEM_PREFERRED_RNG) == 0
             ? 1
             : 0;
}

#elif defined(__APPLE__)

#include <stdint.h>
#include <stdlib.h>
#include <moonbit.h>

MOONBIT_FFI_EXPORT
int32_t agy_ahp_fill_random_bytes(uint8_t *buf, int32_t len) {
  if (len <= 0) {
    return 1;
  }
  arc4random_buf(buf, (size_t)len);
  return 1;
}

#else

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <unistd.h>
#include <moonbit.h>

MOONBIT_FFI_EXPORT
int32_t agy_ahp_fill_random_bytes(uint8_t *buf, int32_t len) {
  if (len <= 0) {
    return 1;
  }
  int fd = open("/dev/urandom", O_RDONLY);
  if (fd < 0) {
    return 0;
  }
  int32_t done = 0;
  while (done < len) {
    ssize_t n = read(fd, buf + done, (size_t)(len - done));
    if (n < 0) {
      if (errno == EINTR) {
        continue;
      }
      close(fd);
      return 0;
    }
    if (n == 0) {
      close(fd);
      return 0;
    }
    done += (int32_t)n;
  }
  close(fd);
  return 1;
}

#endif
