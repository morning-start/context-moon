#include <moonbit.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <io.h>
#endif

/* Read one stdin line (without LF/CR). Empty bytes = EOF or empty line. */
MOONBIT_FFI_EXPORT moonbit_bytes_t cm_cli_read_line(void) {
  size_t cap = 4096;
  size_t len = 0;
  char *buf = (char *)malloc(cap);
  if (buf == NULL) return moonbit_make_bytes(0, 0);
  int c;
  while ((c = fgetc(stdin)) != EOF) {
    if (c == '\n') break;
    if (len + 1 >= cap) {
      cap *= 2;
      char *nb = (char *)realloc(buf, cap);
      if (nb == NULL) { free(buf); return moonbit_make_bytes(0, 0); }
      buf = nb;
    }
    buf[len++] = (char)c;
  }
  if (len > 0 && buf[len - 1] == '\r') len--;
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)len, 0);
  if (len > 0) memcpy(out, buf, len);
  free(buf);
  return out;
}

MOONBIT_FFI_EXPORT void cm_cli_write_stdout(moonbit_bytes_t data) {
  if (data != NULL && Moonbit_array_length(data) > 0) {
    fwrite(data, 1, (size_t)Moonbit_array_length(data), stdout);
  }
  fputc('\n', stdout);
  fflush(stdout);
}
MOONBIT_FFI_EXPORT int32_t cm_cli_stdin_is_tty(void) {
#ifdef _WIN32
  return _isatty(_fileno(stdin)) ? 1 : 0;
#else
  return isatty(fileno(stdin)) ? 1 : 0;
#endif
}
