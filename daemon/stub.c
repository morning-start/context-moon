#include <moonbit.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>

static wchar_t *utf8_to_wide_d(const char *s) {
  int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
  if (n <= 0) return NULL;
  wchar_t *w = (wchar_t *)malloc((size_t)n * sizeof(wchar_t));
  if (w == NULL) return NULL;
  MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n);
  return w;
}

MOONBIT_FFI_EXPORT void cm_daemon_append(moonbit_bytes_t path, moonbit_bytes_t text) {
  int32_t plen = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)plen + 1);
  if (p == NULL) return;
  if (plen > 0) memcpy(p, path, (size_t)plen);
  p[plen] = '\0';
  wchar_t *wp = utf8_to_wide_d(p);
  free(p);
  if (wp == NULL) return;
  FILE *f = _wfopen(wp, L"ab");
  free(wp);
  if (f == NULL) return;
  fwrite(text, 1, (size_t)Moonbit_array_length(text), f);
  fputc('\n', f);
  fclose(f);
}
MOONBIT_FFI_EXPORT int64_t cm_daemon_file_size(moonbit_bytes_t path) {
  int32_t plen = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)plen + 1);
  if (p == NULL) return -1;
  if (plen > 0) memcpy(p, path, (size_t)plen);
  p[plen] = '\0';
  wchar_t *wp = utf8_to_wide_d(p);
  free(p);
  if (wp == NULL) return -1;
  WIN32_FILE_ATTRIBUTE_DATA data;
  int64_t result = -1;
  if (GetFileAttributesExW(wp, GetFileExInfoStandard, &data) &&
      (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
    result = ((int64_t)data.nFileSizeHigh << 32) | (int64_t)data.nFileSizeLow;
  }
  free(wp);
  return result;
}
static volatile LONG g_idle_active = 0;
static volatile LONG g_idle_ms = 0;
static volatile ULONGLONG g_idle_last = 0;

static DWORD WINAPI cm_idle_watchdog(LPVOID unused) {
  (void)unused;
  for (;;) {
    Sleep(100);
    LONG idle = g_idle_ms;
    if (idle <= 0) continue;
    if (g_idle_active == 0 && g_idle_last != 0 && (GetTickCount64() - g_idle_last) >= (ULONGLONG)idle) {
      ExitProcess(0);
    }
  }
  return 0;
}

MOONBIT_FFI_EXPORT void cm_daemon_idle_start(int32_t ms) {
  g_idle_ms = ms;
  g_idle_last = GetTickCount64();
  if (ms > 0) { CreateThread(NULL, 0, cm_idle_watchdog, NULL, 0, NULL); }
}

MOONBIT_FFI_EXPORT void cm_daemon_idle_enter(void) {
  InterlockedIncrement(&g_idle_active);
  g_idle_last = GetTickCount64();
}

MOONBIT_FFI_EXPORT void cm_daemon_idle_leave(void) {
  g_idle_last = GetTickCount64();
  InterlockedDecrement(&g_idle_active);
}

MOONBIT_FFI_EXPORT void cm_daemon_write_file(moonbit_bytes_t path, moonbit_bytes_t text) {
  int32_t plen = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)plen + 1);
  if (p == NULL) return;
  if (plen > 0) memcpy(p, path, (size_t)plen);
  p[plen] = '\0';
  wchar_t *wp = utf8_to_wide_d(p);
  free(p);
  if (wp == NULL) return;
  FILE *f = _wfopen(wp, L"wb");
  free(wp);
  if (f == NULL) return;
  fwrite(text, 1, (size_t)Moonbit_array_length(text), f);
  fclose(f);
}
