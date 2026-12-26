#include <moonbit.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>

static wchar_t *utf8_to_wide(const char *s) {
  int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
  if (n <= 0) return NULL;
  wchar_t *w = (wchar_t *)malloc((size_t)n * sizeof(wchar_t));
  if (w == NULL) return NULL;
  MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n);
  return w;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_tools_read_file(moonbit_bytes_t path) {
  int32_t plen = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)plen + 1);
  if (p == NULL) return moonbit_make_bytes(0, 0);
  if (plen > 0) memcpy(p, path, (size_t)plen);
  p[plen] = '\0';
  wchar_t *wp = utf8_to_wide(p);
  free(p);
  if (wp == NULL) return moonbit_make_bytes(0, 0);
  FILE *f = _wfopen(wp, L"rb");
  free(wp);
  if (f == NULL) return moonbit_make_bytes(0, 0);
  if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return moonbit_make_bytes(0, 0); }
  long size = ftell(f);
  if (size <= 0 || fseek(f, 0, SEEK_SET) != 0) { fclose(f); return moonbit_make_bytes(0, 0); }
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)size, 0);
  if (out == NULL) { fclose(f); return moonbit_make_bytes(0, 0); }
  size_t got = fread(out, 1, (size_t)size, f);
  fclose(f);
  if (got != (size_t)size) return moonbit_make_bytes(0, 0);
  return out;
}
