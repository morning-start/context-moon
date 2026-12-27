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

static HANDLE daemon_create_request_file(moonbit_bytes_t request, DWORD *err) {
  wchar_t tmpdir[MAX_PATH + 2];
  DWORD n = GetTempPathW(MAX_PATH + 1, tmpdir);
  if (n == 0 || n > MAX_PATH + 1) { *err = GetLastError(); return INVALID_HANDLE_VALUE; }
  static volatile LONG counter = 0;
  wchar_t *path = (wchar_t *)malloc((wcslen(tmpdir) + 96) * sizeof(wchar_t));
  if (path == NULL) { *err = ERROR_NOT_ENOUGH_MEMORY; return INVALID_HANDLE_VALUE; }
  SECURITY_ATTRIBUTES sa;
  memset(&sa, 0, sizeof(sa));
  sa.nLength = sizeof(sa);
  sa.bInheritHandle = TRUE;
  HANDLE h = INVALID_HANDLE_VALUE;
  for (int attempt = 0; attempt < 64; attempt++) {
    LONG c = InterlockedIncrement(&counter);
    size_t need = wcslen(tmpdir) + 96;
    _snwprintf(path, need, L"%scm-worker-%lu-%llu-%ld.req", tmpdir,
               (unsigned long)GetCurrentProcessId(), (unsigned long long)GetTickCount64(), (long)c);
    h = CreateFileW(path, GENERIC_READ | GENERIC_WRITE | DELETE,
                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, &sa,
                    CREATE_NEW, FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, NULL);
    if (h != INVALID_HANDLE_VALUE) break;
  }
  free(path);
  if (h == INVALID_HANDLE_VALUE) { *err = GetLastError(); return INVALID_HANDLE_VALUE; }
  DWORD written = 0;
  int32_t len = Moonbit_array_length(request);
  if (len > 0 && !WriteFile(h, request, (DWORD)len, &written, NULL)) {
    *err = GetLastError();
    CloseHandle(h);
    return INVALID_HANDLE_VALUE;
  }
  LARGE_INTEGER zero;
  zero.QuadPart = 0;
  if (!WriteFile(h, "\n", 1, &written, NULL) || !SetFilePointerEx(h, zero, NULL, FILE_BEGIN)) {
    *err = GetLastError();
    CloseHandle(h);
    return INVALID_HANDLE_VALUE;
  }
  return h;
}

/* Hand an already-read tool.call request to a short-lived worker process that
 * writes the response directly to the client's pipe. The daemon keeps serving
 * other connections while ctx_execute/ctx_batch run. */
MOONBIT_FFI_EXPORT int32_t cm_daemon_spawn_worker(int64_t conn_handle, moonbit_bytes_t request) {
  /* Returned failures are stage * 100000 + Win32 error for daemon log diagnosis. */
  if (conn_handle == 0) return 100000 + ERROR_INVALID_HANDLE;
  DWORD err = 0;
  HANDLE hIn = daemon_create_request_file(request, &err);
  if (hIn == INVALID_HANDLE_VALUE) return (int32_t)(100000 + (err == 0 ? ERROR_GEN_FAILURE : err));

  HANDLE hOut = NULL;
  if (!DuplicateHandle(GetCurrentProcess(), (HANDLE)(intptr_t)conn_handle,
                       GetCurrentProcess(), &hOut, 0, TRUE, DUPLICATE_SAME_ACCESS)) {
    err = GetLastError();
    CloseHandle(hIn);
    return (int32_t)(200000 + err);
  }

  SECURITY_ATTRIBUTES sa;
  memset(&sa, 0, sizeof(sa));
  sa.nLength = sizeof(sa);
  sa.bInheritHandle = TRUE;
  HANDLE hNul = CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                            &sa, OPEN_EXISTING, 0, NULL);
  if (hNul == INVALID_HANDLE_VALUE) {
    err = GetLastError();
    CloseHandle(hOut);
    CloseHandle(hIn);
    return (int32_t)(300000 + err);
  }

  wchar_t exe[32768];
  DWORD exe_len = GetModuleFileNameW(NULL, exe, 32768);
  if (exe_len == 0 || exe_len >= 32768) {
    err = GetLastError();
    CloseHandle(hNul);
    CloseHandle(hOut);
    CloseHandle(hIn);
    return (int32_t)(400000 + (err == 0 ? ERROR_GEN_FAILURE : err));
  }
  size_t cmd_cap = (size_t)exe_len + 64;
  wchar_t *cmdline = (wchar_t *)malloc(cmd_cap * sizeof(wchar_t));
  if (cmdline == NULL) {
    CloseHandle(hNul);
    CloseHandle(hOut);
    CloseHandle(hIn);
    return 400000 + ERROR_NOT_ENOUGH_MEMORY;
  }
  cmdline[0] = L'"';
  wcscpy(cmdline + 1, exe);
  wcscat(cmdline, L"\" __exec-worker");

  STARTUPINFOW si;
  memset(&si, 0, sizeof(si));
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESTDHANDLES;
  si.hStdInput = hIn;
  si.hStdOutput = hOut;
  si.hStdError = hNul;
  PROCESS_INFORMATION pi;
  memset(&pi, 0, sizeof(pi));
  BOOL ok = CreateProcessW(exe, cmdline, NULL, NULL, TRUE, CREATE_NO_WINDOW,
                           NULL, NULL, &si, &pi);
  if (ok) {
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
  } else {
    err = GetLastError();
  }
  free(cmdline);
  CloseHandle(hNul);
  CloseHandle(hOut);
  CloseHandle(hIn);
  return ok ? 0 : (int32_t)(500000 + (err == 0 ? ERROR_GEN_FAILURE : err));
}
