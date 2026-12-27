#include <moonbit.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#endif

#ifdef _WIN32
static wchar_t *w(const char *s) { int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0); wchar_t *r = (wchar_t*)malloc((size_t)n*sizeof(wchar_t)); MultiByteToWideChar(CP_UTF8, 0, s, -1, r, n); return r; }
MOONBIT_FFI_EXPORT moonbit_bytes_t cm_probe_read_file(moonbit_bytes_t path) {
  int32_t n = Moonbit_array_length(path); char *p = (char*)malloc((size_t)n+1); if (!p) return moonbit_make_bytes(0,0);
  memcpy(p, path, (size_t)n); p[n] = 0; wchar_t *wp = w(p); free(p); if (!wp) return moonbit_make_bytes(0,0);
  FILE *f = _wfopen(wp, L"rb"); free(wp); if (!f) return moonbit_make_bytes(0,0);
  fseek(f, 0, SEEK_END); long size = ftell(f); if (size <= 0 || fseek(f, 0, SEEK_SET) != 0) { fclose(f); return moonbit_make_bytes(0,0); }
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)size, 0); size_t got = fread(out, 1, (size_t)size, f); fclose(f);
  if (got != (size_t)size) return moonbit_make_bytes(0,0); return out;
}
#else
MOONBIT_FFI_EXPORT moonbit_bytes_t cm_probe_read_file(moonbit_bytes_t path) {
  int32_t n = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)n + 1);
  if (!p) return moonbit_make_bytes(0, 0);
  if (n > 0) memcpy(p, path, (size_t)n);
  p[n] = '\0';
  FILE *f = fopen(p, "rb");
  free(p);
  if (!f) return moonbit_make_bytes(0, 0);
  fseek(f, 0, SEEK_END);
  long size = ftell(f);
  if (size <= 0 || fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)size, 0);
  size_t got = fread(out, 1, (size_t)size, f);
  fclose(f);
  if (got != (size_t)size) return moonbit_make_bytes(0, 0);
  return out;
}
#endif
