// Local IPC transport for context-moon (M1, core/ipc).
//
// Windows: named pipes + per-user SID DACL + single-instance mutex +
// CreateProcess helper + recursive mkdir.
// POSIX: Unix-domain sockets under the per-user runtime directory + flock
// lock file + detached fork/exec + recursive mkdir.
//
// Every function that fails returns a negative platform error code (Win32 or
// errno) or a documented positive code, so the MoonBit layer can build
// actionable IpcError messages without global state.
#ifndef _WIN32
#define _GNU_SOURCE
#endif

#include <moonbit.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0601
#include <windows.h>
#ifdef _MSC_VER
#pragma comment(lib, "advapi32.lib")
#endif
#include <sddl.h>
#include <wchar.h>
#else
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#include <sys/ucred.h>
#endif
#endif

#ifdef _WIN32

#define CM_IPC_ERR_TIMEOUT 0x20000003

#ifndef PIPE_REJECT_REMOTE_CLIENTS
#define PIPE_REJECT_REMOTE_CLIENTS 0x00000008
#endif

#ifndef FILE_FLAG_FIRST_PIPE_INSTANCE
#define FILE_FLAG_FIRST_PIPE_INSTANCE 0x00080000
#endif

#define CM_IPC_MAX_INSTANCES 16
#define CM_IPC_BUFFER_SIZE (64 * 1024)
#define CM_IPC_MAX_LINE (16 * 1024 * 1024)
#define CM_IPC_KEY_MAX 64
#define CM_IPC_SID_MAX 128
#define CM_IPC_NAME_CAP 512
#define CM_IPC_ERR_LINE_TOO_LONG 0x20000001
#define CM_IPC_ERR_EMBEDDED_NEWLINE 0x20000002

/* ------------------------------------------------------------------ */
/* small helpers                                                       */
/* ------------------------------------------------------------------ */

static int32_t cm_len(moonbit_bytes_t b) {
  return b == NULL ? 0 : Moonbit_array_length(b);
}

static moonbit_bytes_t cm_str_to_bytes(const char *s) {
  size_t n = s == NULL ? 0 : strlen(s);
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)n, 0);
  if (n > 0) memcpy(out, s, n);
  return out;
}

/* Copies a MoonBit Bytes into a malloc'd UTF-16 string; NULL on malformed
   UTF-8 or OOM. */
static wchar_t *cm_dup_utf8_wide(const char *s, int32_t n) {
  if (n < 0) return NULL;
  if (n == 0) {
    wchar_t *w = (wchar_t *)malloc(sizeof(wchar_t));
    if (w != NULL) w[0] = 0;
    return w;
  }
  int need = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, n, NULL, 0);
  if (need <= 0) return NULL;
  wchar_t *w = (wchar_t *)malloc(((size_t)need + 1) * sizeof(wchar_t));
  if (w == NULL) return NULL;
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, n, w, need) != need) {
    free(w);
    return NULL;
  }
  w[need] = 0;
  return w;
}

static moonbit_bytes_t cm_wchars_to_bytes(const wchar_t *w, int n) {
  if (n <= 0) return cm_str_to_bytes("");
  int need = WideCharToMultiByte(CP_UTF8, 0, w, n, NULL, 0, NULL, NULL);
  if (need <= 0) return cm_str_to_bytes("");
  moonbit_bytes_t out = moonbit_make_bytes(need, 0);
  WideCharToMultiByte(CP_UTF8, 0, w, n, (char *)out, need, NULL, NULL);
  return out;
}

/* Keeps [a-zA-Z0-9_-], replaces every other UTF-8 byte with '_', truncates
   to max_len bytes. Always NUL-terminates. */
static void cm_sanitize_ascii(const char *in, int32_t n, char *out,
                              size_t cap, size_t max_len) {
  size_t limit = max_len;
  if (cap == 0) return;
  if (limit > cap - 1) limit = cap - 1;
  size_t j = 0;
  for (int32_t i = 0; i < n && j < limit; i++) {
    unsigned char c = (unsigned char)in[i];
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
        (c >= '0' && c <= '9') || c == '-' || c == '_') {
      out[j++] = (char)c;
    } else {
      out[j++] = '_';
    }
  }
  out[j] = 0;
}

/* Current user SID as ASCII string "S-1-...". 0 on success. */
static int cm_user_sid_string(char *out, size_t cap) {
  HANDLE tok = NULL;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &tok)) {
    return (int)GetLastError();
  }
  DWORD len = 0;
  GetTokenInformation(tok, TokenUser, NULL, 0, &len);
  if (len == 0) {
    DWORD e = GetLastError();
    CloseHandle(tok);
    return (int)(e != 0 ? e : ERROR_INVALID_DATA);
  }
  TOKEN_USER *tu = (TOKEN_USER *)malloc((size_t)len);
  if (tu == NULL) {
    CloseHandle(tok);
    return (int)ERROR_NOT_ENOUGH_MEMORY;
  }
  if (!GetTokenInformation(tok, TokenUser, tu, len, &len)) {
    DWORD e = GetLastError();
    free(tu);
    CloseHandle(tok);
    return (int)(e != 0 ? e : ERROR_INVALID_DATA);
  }
  CloseHandle(tok);
  LPSTR sid_str = NULL;
  if (!ConvertSidToStringSidA(tu->User.Sid, &sid_str)) {
    DWORD e = GetLastError();
    free(tu);
    return (int)(e != 0 ? e : ERROR_INVALID_DATA);
  }
  int rc = 0;
  if (sid_str == NULL || strlen(sid_str) + 1 > cap) {
    rc = ERROR_BUFFER_OVERFLOW;
  } else {
    snprintf(out, cap, "%s", sid_str);
  }
  if (sid_str != NULL) LocalFree(sid_str);
  free(tu);
  return rc;
}

/* Builds "D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;<current-user-SID>)" so only
   SYSTEM, Administrators and the current user get access to the endpoint. */
static int cm_build_user_sddl(char *out, size_t cap) {
  HANDLE tok = NULL;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &tok)) {
    return (int)GetLastError();
  }
  DWORD len = 0;
  GetTokenInformation(tok, TokenUser, NULL, 0, &len);
  if (len == 0) {
    DWORD e = GetLastError();
    CloseHandle(tok);
    return (int)(e != 0 ? e : ERROR_INVALID_DATA);
  }
  TOKEN_USER *tu = (TOKEN_USER *)malloc((size_t)len);
  if (tu == NULL) {
    CloseHandle(tok);
    return (int)ERROR_NOT_ENOUGH_MEMORY;
  }
  if (!GetTokenInformation(tok, TokenUser, tu, len, &len)) {
    DWORD e = GetLastError();
    free(tu);
    CloseHandle(tok);
    return (int)(e != 0 ? e : ERROR_INVALID_DATA);
  }
  CloseHandle(tok);
  LPSTR sid_str = NULL;
  if (!ConvertSidToStringSidA(tu->User.Sid, &sid_str)) {
    DWORD e = GetLastError();
    free(tu);
    return (int)(e != 0 ? e : ERROR_INVALID_DATA);
  }
  snprintf(out, cap, "D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;%s)", sid_str);
  LocalFree(sid_str);
  free(tu);
  return 0;
}

static int cm_make_user_sa(SECURITY_ATTRIBUTES *sa, PSECURITY_DESCRIPTOR *sd_out) {
  char sddl[512];
  int rc = cm_build_user_sddl(sddl, sizeof(sddl));
  if (rc != 0) return rc;
  PSECURITY_DESCRIPTOR sd = NULL;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorA(
          sddl, SDDL_REVISION_1, &sd, NULL)) {
    DWORD e = GetLastError();
    if (sd != NULL) LocalFree(sd);
    return (int)(e != 0 ? e : ERROR_INVALID_DATA);
  }
  sa->nLength = sizeof(SECURITY_ATTRIBUTES);
  sa->lpSecurityDescriptor = sd;
  sa->bInheritHandle = FALSE;
  *sd_out = sd;
  return 0;
}

/* ------------------------------------------------------------------ */
/* endpoint names (derived from current user SID + sanitized key)      */
/* ------------------------------------------------------------------ */

static int cm_make_endpoint_name(const char *prefix, const char *suffix,
                                 moonbit_bytes_t key_b, char *out, size_t cap) {
  char sid[CM_IPC_SID_MAX];
  if (cm_user_sid_string(sid, sizeof(sid)) != 0) {
    snprintf(sid, sizeof(sid), "unknown");
  }
  char user_san[CM_IPC_SID_MAX];
  cm_sanitize_ascii(sid, (int32_t)strlen(sid), user_san, sizeof(user_san),
                    sizeof(user_san) - 1);
  char key_san[CM_IPC_KEY_MAX + 1];
  cm_sanitize_ascii((const char *)key_b, cm_len(key_b), key_san,
                    sizeof(key_san), CM_IPC_KEY_MAX);
  if (key_san[0] == 0) snprintf(key_san, sizeof(key_san), "default");
  int n = snprintf(out, cap, "%scontext-moon-%s-%s%s", prefix, user_san,
                   key_san, suffix);
  if (n < 0 || (size_t)n >= cap) return (int)ERROR_BUFFER_OVERFLOW;
  return 0;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_user_id(void) {
  char sid[CM_IPC_SID_MAX];
  if (cm_user_sid_string(sid, sizeof(sid)) != 0) return cm_str_to_bytes("unknown");
  return cm_str_to_bytes(sid);
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_effective_key(moonbit_bytes_t key_b) {
  char key[CM_IPC_KEY_MAX + 1];
  cm_sanitize_ascii((const char *)key_b, cm_len(key_b), key, sizeof(key),
                    CM_IPC_KEY_MAX);
  if (key[0] == 0) snprintf(key, sizeof(key), "default");
  return cm_str_to_bytes(key);
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_pipe_name(moonbit_bytes_t key_b) {
  char name[CM_IPC_NAME_CAP];
  if (cm_make_endpoint_name("\\\\.\\pipe\\", "", key_b, name, sizeof(name)) != 0) {
    return cm_str_to_bytes("");
  }
  return cm_str_to_bytes(name);
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_mutex_name(moonbit_bytes_t key_b) {
  char name[CM_IPC_NAME_CAP];
  if (cm_make_endpoint_name("Local\\", "-singleton", key_b, name, sizeof(name)) !=
      0) {
    return cm_str_to_bytes("");
  }
  return cm_str_to_bytes(name);
}

/* ------------------------------------------------------------------ */
/* error text                                                          */
/* ------------------------------------------------------------------ */

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_error_text(int32_t code) {
  if (code <= 0) return cm_str_to_bytes("");
  wchar_t *msg = NULL;
  DWORD n = FormatMessageW(FORMAT_MESSAGE_ALLOCATE_BUFFER |
                               FORMAT_MESSAGE_FROM_SYSTEM |
                               FORMAT_MESSAGE_IGNORE_INSERTS,
                           NULL, (DWORD)code, 0, (LPWSTR)&msg, 0, NULL);
  if (n == 0 || msg == NULL) {
    if (msg != NULL) LocalFree(msg);
    return cm_str_to_bytes("");
  }
  while (n > 0 && (msg[n - 1] == L'\r' || msg[n - 1] == L'\n' ||
                   msg[n - 1] == L' ' || msg[n - 1] == L'\t')) {
    n--;
  }
  moonbit_bytes_t out = cm_wchars_to_bytes(msg, (int)n);
  LocalFree(msg);
  return out;
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_err_line_too_long(void) {
  return CM_IPC_ERR_LINE_TOO_LONG;
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_err_embedded_newline(void) {
  return CM_IPC_ERR_EMBEDDED_NEWLINE;
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_process_id(void) {
  return (int32_t)GetCurrentProcessId();
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_is_windows(void) { return 1; }

MOONBIT_FFI_EXPORT int32_t cm_ipc_err_timeout(void) {
  return CM_IPC_ERR_TIMEOUT;
}

/* ------------------------------------------------------------------ */
/* single-instance lock (existence-based; one per process)             */
/* ------------------------------------------------------------------ */

static HANDLE g_mutex = NULL;

MOONBIT_FFI_EXPORT int32_t cm_ipc_lock_acquire(moonbit_bytes_t name_b) {
  if (g_mutex != NULL) return 1;
  int32_t n = cm_len(name_b);
  if (n <= 0) return -(int32_t)ERROR_INVALID_NAME;
  wchar_t *name = cm_dup_utf8_wide((const char *)name_b, n);
  if (name == NULL) return -(int32_t)ERROR_NO_UNICODE_TRANSLATION;
  SECURITY_ATTRIBUTES sa;
  PSECURITY_DESCRIPTOR sd = NULL;
  int rc = cm_make_user_sa(&sa, &sd);
  if (rc != 0) {
    free(name);
    return -(int32_t)rc;
  }
  HANDLE m = CreateMutexW(&sa, FALSE, name);
  DWORD e = GetLastError();
  LocalFree(sd);
  free(name);
  if (m == NULL) return -(int32_t)(e != 0 ? e : ERROR_INVALID_HANDLE);
  if (e == ERROR_ALREADY_EXISTS) {
    CloseHandle(m);
    return 1;
  }
  g_mutex = m;
  return 0;
}

MOONBIT_FFI_EXPORT void cm_ipc_lock_release(void) {
  if (g_mutex != NULL) {
    CloseHandle(g_mutex);
    g_mutex = NULL;
  }
}

/* ------------------------------------------------------------------ */
/* server: listener + connections                                      */
/* ------------------------------------------------------------------ */

typedef struct {
  HANDLE pipe;
  wchar_t *name;
} cm_listener;

typedef struct {
  HANDLE pipe;
  unsigned char *buf;
  size_t len;
  int eof;
} cm_conn;

static HANDLE cm_create_pipe_w(const wchar_t *name, int first, int *out_err) {
  SECURITY_ATTRIBUTES sa;
  PSECURITY_DESCRIPTOR sd = NULL;
  int rc = cm_make_user_sa(&sa, &sd);
  if (rc != 0) {
    *out_err = rc;
    return INVALID_HANDLE_VALUE;
  }
  DWORD open_mode = PIPE_ACCESS_DUPLEX |
                     (first ? FILE_FLAG_FIRST_PIPE_INSTANCE : 0);
  DWORD pipe_mode = PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT |
                    PIPE_REJECT_REMOTE_CLIENTS;
  HANDLE h = CreateNamedPipeW(name, open_mode, pipe_mode,
                              CM_IPC_MAX_INSTANCES, CM_IPC_BUFFER_SIZE,
                              CM_IPC_BUFFER_SIZE, 0, &sa);
  DWORD e = GetLastError();
  if (h == INVALID_HANDLE_VALUE) *out_err = (int)(e != 0 ? e : ERROR_INVALID_HANDLE);
  LocalFree(sd);
  return h;
}

MOONBIT_FFI_EXPORT int64_t cm_ipc_listen(moonbit_bytes_t pipe_name_b) {
  int32_t n = cm_len(pipe_name_b);
  if (n <= 0) return -(int64_t)ERROR_INVALID_NAME;
  wchar_t *name = cm_dup_utf8_wide((const char *)pipe_name_b, n);
  if (name == NULL) return -(int64_t)ERROR_NO_UNICODE_TRANSLATION;
  int err = 0;
  HANDLE h = cm_create_pipe_w(name, 1, &err);
  if (h == INVALID_HANDLE_VALUE) {
    free(name);
    return -(int64_t)(err != 0 ? err : ERROR_INVALID_HANDLE);
  }
  cm_listener *l = (cm_listener *)malloc(sizeof(cm_listener));
  if (l == NULL) {
    CloseHandle(h);
    free(name);
    return -(int64_t)ERROR_NOT_ENOUGH_MEMORY;
  }
  l->pipe = h;
  l->name = name;
  return (int64_t)(intptr_t)l;
}

MOONBIT_FFI_EXPORT int64_t cm_ipc_accept(int64_t lh) {
  cm_listener *l = (cm_listener *)(intptr_t)lh;
  if (l == NULL || l->pipe == INVALID_HANDLE_VALUE || l->name == NULL) {
    return -(int64_t)ERROR_INVALID_HANDLE;
  }
  HANDLE p = l->pipe;
  int err = 0;
  for (;;) {
    BOOL ok = ConnectNamedPipe(p, NULL);
    if (ok) break;
    DWORD e = GetLastError();
    if (e == ERROR_PIPE_CONNECTED) break;
    if (e == ERROR_NO_DATA) {
      /* A client connected and vanished before accept; recycle the instance
         and keep waiting instead of surfacing a transient error. */
      DisconnectNamedPipe(p);
      CloseHandle(p);
      p = cm_create_pipe_w(l->name, 0, &err);
      if (p == INVALID_HANDLE_VALUE) {
        l->pipe = INVALID_HANDLE_VALUE;
        return -(int64_t)(err != 0 ? err : ERROR_INVALID_HANDLE);
      }
      l->pipe = p;
      continue;
    }
    return -(int64_t)(e != 0 ? e : ERROR_INVALID_HANDLE);
  }
  /* Create the next listening instance before handing out this connection,
     so a second client can connect and wait while the first is served. */
  HANDLE next = cm_create_pipe_w(l->name, 0, &err);
  if (next == INVALID_HANDLE_VALUE) {
    DisconnectNamedPipe(p);
    CloseHandle(p);
    l->pipe = INVALID_HANDLE_VALUE;
    return -(int64_t)(err != 0 ? err : ERROR_INVALID_HANDLE);
  }
  cm_conn *c = (cm_conn *)calloc(1, sizeof(cm_conn));
  unsigned char *buf = (unsigned char *)malloc(CM_IPC_BUFFER_SIZE);
  if (c == NULL || buf == NULL) {
    free(c);
    free(buf);
    DisconnectNamedPipe(p);
    CloseHandle(p);
    l->pipe = next;
    return -(int64_t)ERROR_NOT_ENOUGH_MEMORY;
  }
  c->pipe = p;
  c->buf = buf;
  c->len = 0;
  c->eof = 0;
  l->pipe = next;
  return (int64_t)(intptr_t)c;
}

MOONBIT_FFI_EXPORT void cm_ipc_listener_close(int64_t lh) {
  cm_listener *l = (cm_listener *)(intptr_t)lh;
  if (l == NULL) return;
  if (l->pipe != INVALID_HANDLE_VALUE && l->pipe != NULL) {
    DisconnectNamedPipe(l->pipe);
    CloseHandle(l->pipe);
  }
  free(l->name);
  free(l);
}

/* ------------------------------------------------------------------ */
/* client                                                              */
/* ------------------------------------------------------------------ */

MOONBIT_FFI_EXPORT int64_t cm_ipc_connect(moonbit_bytes_t pipe_name_b,
                                          int32_t timeout_ms) {
  int32_t n = cm_len(pipe_name_b);
  if (n <= 0) return -(int64_t)ERROR_INVALID_NAME;
  wchar_t *name = cm_dup_utf8_wide((const char *)pipe_name_b, n);
  if (name == NULL) return -(int64_t)ERROR_NO_UNICODE_TRANSLATION;
  if (timeout_ms < 0) timeout_ms = 0;
  ULONGLONG start = GetTickCount64();
  ULONGLONG deadline = start + (ULONGLONG)timeout_ms;
  DWORD last = ERROR_FILE_NOT_FOUND;
  HANDLE found = INVALID_HANDLE_VALUE;
  for (;;) {
    HANDLE h = CreateFileW(name, GENERIC_READ | GENERIC_WRITE, 0, NULL,
                           OPEN_EXISTING, 0, NULL);
    if (h != INVALID_HANDLE_VALUE) {
      found = h;
      break;
    }
    DWORD e = GetLastError();
    last = e;
    ULONGLONG now = GetTickCount64();
    if (e == ERROR_PIPE_BUSY) {
      if (now >= deadline) {
        last = ERROR_SEM_TIMEOUT;
        break;
      }
      ULONGLONG rem = deadline - now;
      DWORD wait = rem > 0x7FFFFFFFULL ? 0x7FFFFFFF : (DWORD)rem;
      if (!WaitNamedPipeW(name, wait)) {
        DWORD we = GetLastError();
        if (we == ERROR_SEM_TIMEOUT) last = ERROR_SEM_TIMEOUT;
      }
      continue;
    }
    if (e == ERROR_FILE_NOT_FOUND) {
      if (now >= deadline) break;
      ULONGLONG rem = deadline - now;
      DWORD sl = rem > 25 ? 25 : (DWORD)rem;
      if (sl == 0) sl = 1;
      Sleep(sl);
      continue;
    }
    break;
  }
  free(name);
  if (found != INVALID_HANDLE_VALUE) {
    cm_conn *c = (cm_conn *)calloc(1, sizeof(cm_conn));
    unsigned char *buf = (unsigned char *)malloc(CM_IPC_BUFFER_SIZE);
    if (c == NULL || buf == NULL) {
      free(c);
      free(buf);
      CloseHandle(found);
      return -(int64_t)ERROR_NOT_ENOUGH_MEMORY;
    }
    c->pipe = found;
    c->buf = buf;
    c->len = 0;
    c->eof = 0;
    return (int64_t)(intptr_t)c;
  }
  if (last == 0) last = ERROR_FILE_NOT_FOUND;
  return -(int64_t)last;
}

/* ------------------------------------------------------------------ */
/* read_line / write_line                                              */
/* ------------------------------------------------------------------ */

/* Layout: 4-byte little-endian status, then payload. status 0 = line,
   1 = EOF, negative = -error code. */
static moonbit_bytes_t cm_blob(int32_t status, const unsigned char *data,
                               int32_t len) {
  if (len < 0) len = 0;
  int32_t total = 4 + len;
  moonbit_bytes_t out = moonbit_make_bytes(total, 0);
  memcpy(out, &status, 4);
  if (len > 0 && data != NULL) memcpy((unsigned char *)out + 4, data, (size_t)len);
  return out;
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_blob_status(moonbit_bytes_t b) {
  int32_t status = 0;
  if (b != NULL && Moonbit_array_length(b) >= 4) memcpy(&status, b, 4);
  return status;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_blob_payload(moonbit_bytes_t b) {
  int32_t n = cm_len(b);
  int32_t len = n > 4 ? n - 4 : 0;
  moonbit_bytes_t out = moonbit_make_bytes(len, 0);
  if (len > 0) memcpy(out, (const unsigned char *)b + 4, (size_t)len);
  return out;
}

static int cm_line_append(unsigned char **line, size_t *len, size_t *cap,
                          const unsigned char *src, size_t n) {
  if (n == 0) return 1;
  if (*len + n > *cap) {
    size_t ncap = *cap != 0 ? *cap : 4096;
    while (ncap < *len + n) {
      if (ncap >= CM_IPC_MAX_LINE) {
        ncap = CM_IPC_MAX_LINE;
        break;
      }
      ncap *= 2;
    }
    if (ncap < *len + n) return 0;
    unsigned char *p = (unsigned char *)realloc(*line, ncap);
    if (p == NULL) return 0;
    *line = p;
    *cap = ncap;
  }
  memcpy(*line + *len, src, n);
  *len += n;
  return 1;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_read_line(int64_t ch) {
  cm_conn *c = (cm_conn *)(intptr_t)ch;
  if (c == NULL || c->pipe == INVALID_HANDLE_VALUE || c->buf == NULL) {
    return cm_blob(-(int32_t)ERROR_INVALID_HANDLE, NULL, 0);
  }
  unsigned char *line = NULL;
  size_t line_len = 0;
  size_t line_cap = 0;
  int overflow = 0;
  int have_any = 0;
  for (;;) {
    unsigned char *nl = NULL;
    for (size_t i = 0; i < c->len; i++) {
      if (c->buf[i] == '\n') {
        nl = c->buf + i;
        break;
      }
    }
    if (nl != NULL) {
      size_t take = (size_t)(nl - c->buf);
      if (take > 0) {
        have_any = 1;
        if (!overflow) {
          if (line_len + take > CM_IPC_MAX_LINE) {
            overflow = 1;
          } else if (!cm_line_append(&line, &line_len, &line_cap, c->buf, take)) {
            free(line);
            return cm_blob(-(int32_t)ERROR_NOT_ENOUGH_MEMORY, NULL, 0);
          }
        }
      }
      size_t remain = c->len - take - 1;
      if (remain > 0) memmove(c->buf, nl + 1, remain);
      c->len = remain;
      if (overflow) {
        free(line);
        return cm_blob(-CM_IPC_ERR_LINE_TOO_LONG, NULL, 0);
      }
      if (line_len > 0 && line[line_len - 1] == '\r') line_len--;
      moonbit_bytes_t out = cm_blob(0, line, (int32_t)line_len);
      free(line);
      return out;
    }
    if (c->len > 0) {
      have_any = 1;
      if (!overflow) {
        if (line_len + c->len > CM_IPC_MAX_LINE) {
          overflow = 1;
        } else if (!cm_line_append(&line, &line_len, &line_cap, c->buf, c->len)) {
          free(line);
          return cm_blob(-(int32_t)ERROR_NOT_ENOUGH_MEMORY, NULL, 0);
        }
      }
      c->len = 0;
    }
    if (c->eof) {
      if (!have_any && !overflow) {
        free(line);
        return cm_blob(1, NULL, 0);
      }
      if (overflow) {
        free(line);
        return cm_blob(-CM_IPC_ERR_LINE_TOO_LONG, NULL, 0);
      }
      if (line_len > 0 && line[line_len - 1] == '\r') line_len--;
      moonbit_bytes_t out = cm_blob(0, line, (int32_t)line_len);
      free(line);
      return out;
    }
    DWORD n = 0;
    if (!ReadFile(c->pipe, c->buf, CM_IPC_BUFFER_SIZE, &n, NULL)) {
      DWORD e = GetLastError();
      if (e == ERROR_BROKEN_PIPE || e == ERROR_PIPE_NOT_CONNECTED ||
          e == ERROR_NO_DATA) {
        c->eof = 1;
        continue;
      }
      free(line);
      return cm_blob(-(int32_t)(e != 0 ? e : ERROR_BROKEN_PIPE), NULL, 0);
    }
    if (n == 0) {
      c->eof = 1;
      continue;
    }
    c->len = (size_t)n;
  }
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_write_line(int64_t ch, moonbit_bytes_t line) {
  cm_conn *c = (cm_conn *)(intptr_t)ch;
  if (c == NULL || c->pipe == INVALID_HANDLE_VALUE) {
    return (int32_t)ERROR_INVALID_HANDLE;
  }
  int32_t n = cm_len(line);
  if (n > CM_IPC_MAX_LINE) return (int32_t)CM_IPC_ERR_LINE_TOO_LONG;
  const unsigned char *p = (const unsigned char *)line;
  for (int32_t i = 0; i < n; i++) {
    if (p[i] == '\n') return (int32_t)CM_IPC_ERR_EMBEDDED_NEWLINE;
  }
  int32_t total = n + 1;
  unsigned char *buf = (unsigned char *)malloc((size_t)total);
  if (buf == NULL) return (int32_t)ERROR_NOT_ENOUGH_MEMORY;
  if (n > 0) memcpy(buf, p, (size_t)n);
  buf[n] = '\n';
  int32_t off = 0;
  DWORD e = 0;
  while (off < total) {
    DWORD wrote = 0;
    if (!WriteFile(c->pipe, buf + off, (DWORD)(total - off), &wrote, NULL)) {
      e = GetLastError();
      break;
    }
    if (wrote == 0) {
      e = ERROR_BROKEN_PIPE;
      break;
    }
    off += (int32_t)wrote;
  }
  free(buf);
  return e == 0 ? 0 : (int32_t)e;
}

MOONBIT_FFI_EXPORT int64_t cm_ipc_conn_pipe(int64_t ch) {
  cm_conn *c = (cm_conn *)(intptr_t)ch;
  if (c == NULL) return 0;
  return (int64_t)(intptr_t)c->pipe;
}

/* Close this process's handle without disconnecting the pipe instance, so a
 * duplicated handle held by a worker process can still write the response. */
MOONBIT_FFI_EXPORT void cm_ipc_conn_detach(int64_t ch) {
  cm_conn *c = (cm_conn *)(intptr_t)ch;
  if (c == NULL) return;
  if (c->pipe != NULL && c->pipe != INVALID_HANDLE_VALUE) {
    CloseHandle(c->pipe);
    c->pipe = INVALID_HANDLE_VALUE;
  }
  free(c->buf);
  c->buf = NULL;
  free(c);
}

MOONBIT_FFI_EXPORT void cm_ipc_conn_close(int64_t ch) {
  cm_conn *c = (cm_conn *)(intptr_t)ch;
  if (c == NULL) return;
  if (c->pipe != INVALID_HANDLE_VALUE && c->pipe != NULL) {
    DisconnectNamedPipe(c->pipe);
    CloseHandle(c->pipe);
    c->pipe = INVALID_HANDLE_VALUE;
  }
  free(c->buf);
  c->buf = NULL;
  free(c);
}

/* ------------------------------------------------------------------ */
/* directories                                                         */
/* ------------------------------------------------------------------ */

static int32_t cm_ensure_one_dir(wchar_t *path) {
  DWORD attrs = GetFileAttributesW(path);
  if (attrs != INVALID_FILE_ATTRIBUTES) {
    return (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0 ? 0 : (int32_t)ERROR_DIRECTORY;
  }
  if (CreateDirectoryW(path, NULL)) return 0;
  DWORD e = GetLastError();
  if (e == ERROR_ALREADY_EXISTS) {
    attrs = GetFileAttributesW(path);
    if (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) {
      return 0;
    }
    return (int32_t)ERROR_DIRECTORY;
  }
  return (int32_t)(e != 0 ? e : ERROR_INVALID_HANDLE);
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_ensure_dir(moonbit_bytes_t path_b) {
  int32_t n = cm_len(path_b);
  if (n <= 0) return (int32_t)ERROR_INVALID_NAME;
  wchar_t *w = cm_dup_utf8_wide((const char *)path_b, n);
  if (w == NULL) return (int32_t)ERROR_NO_UNICODE_TRANSLATION;
  size_t len = wcslen(w);
  for (size_t i = 0; i < len; i++) {
    if (w[i] == L'/') w[i] = L'\\';
  }
  while (len > 1 && w[len - 1] == L'\\') {
    /* Keep "C:\\" intact; strip other trailing separators. */
    if (len == 3 && w[1] == L':' && w[2] == L'\\') break;
    w[--len] = 0;
  }
  if (len == 0) {
    free(w);
    return (int32_t)ERROR_INVALID_NAME;
  }
  /* Root prefix that must not be created: drive (C:) or UNC (\\srv\share). */
  size_t root_len = 0;
  if (len >= 2 && w[1] == L':') {
    root_len = 2;
  } else if (len >= 2 && w[0] == L'\\' && w[1] == L'\\') {
    int parts = 0;
    size_t i = 2;
    while (i < len) {
      if (w[i] == L'\\') {
        parts++;
        if (parts == 2) {
          root_len = i;
          break;
        }
      }
      i++;
    }
    if (root_len == 0) {
      /* "\\server\share" without a trailing component is the root itself. */
      free(w);
      return 0;
    }
  }
  int32_t rc = 0;
  for (size_t i = root_len + 1; i < len; i++) {
    if (w[i] == L'\\') {
      w[i] = 0;
      rc = cm_ensure_one_dir(w);
      w[i] = L'\\';
      if (rc != 0) {
        free(w);
        return rc;
      }
    }
  }
  rc = cm_ensure_one_dir(w);
  free(w);
  return rc;
}

/* ------------------------------------------------------------------ */
/* detached spawn                                                      */
/* ------------------------------------------------------------------ */

MOONBIT_FFI_EXPORT int32_t cm_ipc_spawn_detached(moonbit_bytes_t exe_b,
                                                 moonbit_bytes_t suffix_b) {
  int32_t en = cm_len(exe_b);
  int32_t sn = cm_len(suffix_b);
  if (en <= 0) return (int32_t)ERROR_INVALID_NAME;
  wchar_t *exe = cm_dup_utf8_wide((const char *)exe_b, en);
  wchar_t *suffix = cm_dup_utf8_wide((const char *)suffix_b, sn);
  if (exe == NULL || suffix == NULL) {
    free(exe);
    free(suffix);
    return (int32_t)ERROR_NO_UNICODE_TRANSLATION;
  }
  size_t elen = wcslen(exe);
  size_t slen = wcslen(suffix);
  /* Application name is passed separately; argv[0] is a quoted copy of it
     and the caller's suffix is appended verbatim (no shell involved). */
  wchar_t *cmd = (wchar_t *)malloc((elen + slen + 8) * sizeof(wchar_t));
  if (cmd == NULL) {
    free(exe);
    free(suffix);
    return (int32_t)ERROR_NOT_ENOUGH_MEMORY;
  }
  size_t pos = 0;
  cmd[pos++] = L'"';
  wmemcpy(cmd + pos, exe, elen);
  pos += elen;
  cmd[pos++] = L'"';
  if (slen > 0) {
    cmd[pos++] = L' ';
    wmemcpy(cmd + pos, suffix, slen);
    pos += slen;
  }
  cmd[pos] = 0;
  STARTUPINFOW si;
  PROCESS_INFORMATION pi;
  ZeroMemory(&si, sizeof(si));
  ZeroMemory(&pi, sizeof(pi));
  si.cb = sizeof(si);
  DWORD flags = DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP;
  /* bInheritHandles=FALSE: no standard handles or other handles are
     inherited. Try to break away from a job object; if the job forbids it
     (ERROR_ACCESS_DENIED), fall back to a plain detached spawn. */
  BOOL ok = CreateProcessW(exe, cmd, NULL, NULL, FALSE,
                           flags | CREATE_BREAKAWAY_FROM_JOB, NULL, NULL, &si,
                           &pi);
  if (!ok && GetLastError() == ERROR_ACCESS_DENIED) {
    ok = CreateProcessW(exe, cmd, NULL, NULL, FALSE, flags, NULL, NULL, &si,
                        &pi);
  }
  DWORD e = ok ? 0 : GetLastError();
  if (ok) {
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
  }
  free(cmd);
  free(exe);
  free(suffix);
  return ok ? 0 : (int32_t)(e != 0 ? e : ERROR_INVALID_HANDLE);
}

#else /* POSIX */

#define CM_IPC_MAX_LINE (16 * 1024 * 1024)
#define CM_IPC_KEY_MAX 64
#define CM_IPC_NAME_CAP 1024
#define CM_IPC_ERR_LINE_TOO_LONG 0x20000001
#define CM_IPC_ERR_EMBEDDED_NEWLINE 0x20000002
#define CM_IPC_ERR_TIMEOUT 0x20000003

#ifndef O_CLOEXEC
#define O_CLOEXEC 0
#endif

/* ------------------------------------------------------------------ */
/* small helpers                                                       */
/* ------------------------------------------------------------------ */

static int32_t cm_len(moonbit_bytes_t b) {
  return b == NULL ? 0 : Moonbit_array_length(b);
}

static moonbit_bytes_t cm_str_to_bytes(const char *s) {
  size_t n = s == NULL ? 0 : strlen(s);
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)n, 0);
  if (n > 0) memcpy(out, s, n);
  return out;
}

static char *cm_dup_bytes(const char *src, int32_t n) {
  if (n < 0) return NULL;
  char *out = (char *)malloc((size_t)n + 1);
  if (out == NULL) return NULL;
  if (n > 0) memcpy(out, src, (size_t)n);
  out[n] = '\0';
  return out;
}

/* Keeps [a-zA-Z0-9_-], replaces every other UTF-8 byte with '_', truncates
   to max_len bytes. Always NUL-terminates. */
static void cm_sanitize_ascii(const char *in, int32_t n, char *out,
                              size_t cap, size_t max_len) {
  size_t limit = max_len;
  if (cap == 0) return;
  if (limit > cap - 1) limit = cap - 1;
  size_t j = 0;
  for (int32_t i = 0; i < n && j < limit; i++) {
    unsigned char c = (unsigned char)in[i];
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
        (c >= '0' && c <= '9') || c == '-' || c == '_') {
      out[j++] = (char)c;
    } else {
      out[j++] = '_';
    }
  }
  out[j] = 0;
}

static int cm_mkdir_p(const char *path, mode_t mode) {
  if (path == NULL || path[0] == '\0') return EINVAL;
  size_t len = strlen(path);
  if (len >= CM_IPC_NAME_CAP) return ENAMETOOLONG;
  char tmp[CM_IPC_NAME_CAP];
  memcpy(tmp, path, len + 1);
  while (len > 1 && tmp[len - 1] == '/') tmp[--len] = '\0';
  if (len == 0) return EINVAL;
  for (size_t i = 1; i < len; i++) {
    if (tmp[i] != '/') continue;
    if (tmp[i - 1] == '/') continue;
    tmp[i] = '\0';
    if (mkdir(tmp, mode) != 0 && errno != EEXIST) return errno;
    tmp[i] = '/';
  }
  if (mkdir(tmp, mode) != 0 && errno != EEXIST) return errno;
  struct stat st;
  if (stat(tmp, &st) != 0) return errno;
  if (!S_ISDIR(st.st_mode)) return ENOTDIR;
  return 0;
}

static int cm_ensure_parent_dirs(const char *path) {
  size_t len = strlen(path);
  if (len >= CM_IPC_NAME_CAP) return ENAMETOOLONG;
  char tmp[CM_IPC_NAME_CAP];
  memcpy(tmp, path, len + 1);
  char *slash = strrchr(tmp, '/');
  if (slash == NULL || slash == tmp) return 0;
  *slash = '\0';
  return cm_mkdir_p(tmp, 0700);
}

static int cm_write_all(int fd, const unsigned char *buf, size_t len);

static void cm_prepare_socket(int fd) {
#ifdef SO_NOSIGPIPE
  int on = 1;
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
#else
  (void)fd;
#endif
}

static int cm_write_all(int fd, const unsigned char *buf, size_t len) {
  size_t off = 0;
  while (off < len) {
#ifdef MSG_NOSIGNAL
    ssize_t n = send(fd, (const char *)buf + off, len - off, MSG_NOSIGNAL);
#else
    ssize_t n = write(fd, buf + off, len - off);
#endif
    if (n < 0) {
      if (errno == EINTR) continue;
      return errno;
    }
    if (n == 0) return EPIPE;
    off += (size_t)n;
  }
  return 0;
}

static int cm_ipc_run_dir(char *out, size_t cap) {
  const char *data = getenv("CONTEXT_MODE_DATA_DIR");
  int n = 0;
  if (data != NULL && data[0] != '\0') {
    n = snprintf(out, cap, "%s/context-moon/run", data);
  } else {
    const char *home = getenv("HOME");
    if (home != NULL && home[0] != '\0') {
      n = snprintf(out, cap, "%s/.context-mode/context-moon/run", home);
    } else {
      n = snprintf(out, cap, "/tmp/context-moon-%lu/run",
                   (unsigned long)geteuid());
    }
  }
  if (n < 0 || (size_t)n >= cap) return ENAMETOOLONG;
  return 0;
}

static int cm_make_endpoint_name(const char *suffix, moonbit_bytes_t key_b,
                                 char *out, size_t cap) {
  char run[CM_IPC_NAME_CAP];
  int rc = cm_ipc_run_dir(run, sizeof(run));
  if (rc != 0) return rc;
  char key_san[CM_IPC_KEY_MAX + 1];
  cm_sanitize_ascii((const char *)key_b, cm_len(key_b), key_san,
                    sizeof(key_san), CM_IPC_KEY_MAX);
  if (key_san[0] == 0) snprintf(key_san, sizeof(key_san), "default");
  int n = snprintf(out, cap, "%s/context-moon-%lu-%s%s", run,
                   (unsigned long)geteuid(), key_san, suffix);
  if (n < 0 || (size_t)n >= cap) return ENAMETOOLONG;
  return 0;
}

/* ------------------------------------------------------------------ */
/* endpoint names, user id, error text                                 */
/* ------------------------------------------------------------------ */

MOONBIT_FFI_EXPORT int32_t cm_ipc_is_windows(void) { return 0; }

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_user_id(void) {
  char buf[32];
  snprintf(buf, sizeof(buf), "%lu", (unsigned long)geteuid());
  return cm_str_to_bytes(buf);
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_effective_key(moonbit_bytes_t key_b) {
  char key[CM_IPC_KEY_MAX + 1];
  cm_sanitize_ascii((const char *)key_b, cm_len(key_b), key, sizeof(key),
                    CM_IPC_KEY_MAX);
  if (key[0] == 0) snprintf(key, sizeof(key), "default");
  return cm_str_to_bytes(key);
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_pipe_name(moonbit_bytes_t key_b) {
  char name[CM_IPC_NAME_CAP];
  if (cm_make_endpoint_name(".sock", key_b, name, sizeof(name)) != 0) {
    return cm_str_to_bytes("");
  }
  return cm_str_to_bytes(name);
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_mutex_name(moonbit_bytes_t key_b) {
  char name[CM_IPC_NAME_CAP];
  if (cm_make_endpoint_name(".lock", key_b, name, sizeof(name)) != 0) {
    return cm_str_to_bytes("");
  }
  return cm_str_to_bytes(name);
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_error_text(int32_t code) {
  if (code <= 0) return cm_str_to_bytes("");
  return cm_str_to_bytes(strerror(code));
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_err_line_too_long(void) {
  return CM_IPC_ERR_LINE_TOO_LONG;
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_err_embedded_newline(void) {
  return CM_IPC_ERR_EMBEDDED_NEWLINE;
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_err_timeout(void) { return CM_IPC_ERR_TIMEOUT; }

MOONBIT_FFI_EXPORT int32_t cm_ipc_process_id(void) { return (int32_t)getpid(); }

/* ------------------------------------------------------------------ */
/* single-instance lock (flock on a per-user lock file)                */
/* ------------------------------------------------------------------ */

static int g_lock_fd = -1;

MOONBIT_FFI_EXPORT int32_t cm_ipc_lock_acquire(moonbit_bytes_t name_b) {
  if (g_lock_fd >= 0) return 1;
  int32_t n = cm_len(name_b);
  if (n <= 0) return -EINVAL;
  char *name = cm_dup_bytes((const char *)name_b, n);
  if (name == NULL) return -ENOMEM;
  int rc = cm_ensure_parent_dirs(name);
  if (rc != 0) {
    free(name);
    return -rc;
  }
  int fd = open(name, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  free(name);
  if (fd < 0) return -errno;
  if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
    int e = errno;
    close(fd);
    if (e == EWOULDBLOCK || e == EAGAIN) return 1;
    return -e;
  }
  g_lock_fd = fd;
  return 0;
}

MOONBIT_FFI_EXPORT void cm_ipc_lock_release(void) {
  if (g_lock_fd >= 0) {
    close(g_lock_fd);
    g_lock_fd = -1;
  }
}

/* ------------------------------------------------------------------ */
/* server: listener + connections                                      */
/* ------------------------------------------------------------------ */

typedef struct {
  int fd;
  char *path;
} cm_listener;

typedef struct {
  int fd;
  unsigned char *buf;
  size_t len;
  int eof;
} cm_conn;

static int cm_fill_sun(struct sockaddr_un *addr, const char *path) {
  memset(addr, 0, sizeof(*addr));
  addr->sun_family = AF_UNIX;
  size_t n = strlen(path);
  if (n >= sizeof(addr->sun_path)) return ENAMETOOLONG;
  memcpy(addr->sun_path, path, n + 1);
  return 0;
}

MOONBIT_FFI_EXPORT int64_t cm_ipc_listen(moonbit_bytes_t pipe_name_b) {
  int32_t n = cm_len(pipe_name_b);
  if (n <= 0) return -(int64_t)EINVAL;
  char *path = cm_dup_bytes((const char *)pipe_name_b, n);
  if (path == NULL) return -(int64_t)ENOMEM;
  int rc = cm_ensure_parent_dirs(path);
  if (rc != 0) {
    free(path);
    return -(int64_t)rc;
  }
  struct sockaddr_un addr;
  rc = cm_fill_sun(&addr, path);
  if (rc != 0) {
    free(path);
    return -(int64_t)rc;
  }
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) {
    int e = errno;
    free(path);
    return -(int64_t)e;
  }
  cm_prepare_socket(fd);

  /* Refuse to unlink a live endpoint. A socket that nobody is listening on
     is a stale leftover from a previous daemon and can be replaced safely. */
  struct stat st;
  if (lstat(path, &st) == 0) {
    if (!S_ISSOCK(st.st_mode)) {
      close(fd);
      free(path);
      return -(int64_t)EADDRINUSE;
    }
    int probe = socket(AF_UNIX, SOCK_STREAM, 0);
    if (probe < 0) {
      int e = errno;
      close(fd);
      free(path);
      return -(int64_t)e;
    }
    int connected = connect(probe, (struct sockaddr *)&addr, sizeof(addr)) == 0;
    int probe_err = errno;
    close(probe);
    if (connected) {
      close(fd);
      free(path);
      return -(int64_t)EADDRINUSE;
    }
    if (probe_err != ECONNREFUSED && probe_err != ENOENT) {
      close(fd);
      free(path);
      return -(int64_t)probe_err;
    }
    if (unlink(path) != 0 && errno != ENOENT) {
      int e = errno;
      close(fd);
      free(path);
      return -(int64_t)e;
    }
  } else if (errno != ENOENT) {
    int e = errno;
    close(fd);
    free(path);
    return -(int64_t)e;
  }

  if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
    int e = errno;
    close(fd);
    free(path);
    return -(int64_t)e;
  }
  if (chmod(path, 0600) != 0) {
    int e = errno;
    close(fd);
    unlink(path);
    free(path);
    return -(int64_t)e;
  }
  if (listen(fd, 16) != 0) {
    int e = errno;
    close(fd);
    unlink(path);
    free(path);
    return -(int64_t)e;
  }
  cm_listener *l = (cm_listener *)calloc(1, sizeof(cm_listener));
  if (l == NULL) {
    close(fd);
    unlink(path);
    free(path);
    return -(int64_t)ENOMEM;
  }
  l->fd = fd;
  l->path = path;
  return (int64_t)(intptr_t)l;
}

static int cm_peer_is_same_user(int fd) {
#if defined(__linux__)
  struct ucred cred;
  socklen_t len = sizeof(cred);
  if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) != 0) return 0;
  return cred.uid == geteuid() ? 1 : 0;
#elif defined(__APPLE__)
  uid_t euid = (uid_t)-1;
  gid_t egid = (gid_t)-1;
  if (getpeereid(fd, &euid, &egid) != 0) return 0;
  return euid == geteuid() ? 1 : 0;
#else
  (void)fd;
  return 1;
#endif
}

MOONBIT_FFI_EXPORT int64_t cm_ipc_accept(int64_t lh) {
  cm_listener *l = (cm_listener *)(intptr_t)lh;
  if (l == NULL || l->fd < 0) return -(int64_t)EBADF;
  for (;;) {
    int fd = accept(l->fd, NULL, NULL);
    if (fd < 0) {
      if (errno == EINTR) continue;
      return -(int64_t)errno;
    }
    cm_prepare_socket(fd);
    if (!cm_peer_is_same_user(fd)) {
      close(fd);
      continue;
    }
    cm_conn *c = (cm_conn *)calloc(1, sizeof(cm_conn));
    unsigned char *buf = (unsigned char *)malloc(64 * 1024);
    if (c == NULL || buf == NULL) {
      free(c);
      free(buf);
      close(fd);
      return -(int64_t)ENOMEM;
    }
    c->fd = fd;
    c->buf = buf;
    return (int64_t)(intptr_t)c;
  }
}

MOONBIT_FFI_EXPORT void cm_ipc_listener_close(int64_t lh) {
  cm_listener *l = (cm_listener *)(intptr_t)lh;
  if (l == NULL) return;
  if (l->fd >= 0) close(l->fd);
  if (l->path != NULL) {
    unlink(l->path);
    free(l->path);
  }
  free(l);
}

/* ------------------------------------------------------------------ */
/* client                                                              */
/* ------------------------------------------------------------------ */

static int64_t cm_now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void cm_sleep_ms(int32_t ms) {
  if (ms <= 0) return;
  struct timespec pause;
  pause.tv_sec = ms / 1000;
  pause.tv_nsec = (long)(ms % 1000) * 1000000L;
  nanosleep(&pause, NULL);
}

MOONBIT_FFI_EXPORT int64_t cm_ipc_connect(moonbit_bytes_t pipe_name_b,
                                          int32_t timeout_ms) {
  int32_t n = cm_len(pipe_name_b);
  if (n <= 0) return -(int64_t)EINVAL;
  char *path = cm_dup_bytes((const char *)pipe_name_b, n);
  if (path == NULL) return -(int64_t)ENOMEM;
  struct sockaddr_un addr;
  int rc = cm_fill_sun(&addr, path);
  free(path);
  if (rc != 0) return -(int64_t)rc;
  if (timeout_ms < 0) timeout_ms = 0;
  int64_t deadline = cm_now_ms() + timeout_ms;
  int last = ENOENT;
  for (;;) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -(int64_t)errno;
    cm_prepare_socket(fd);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
      cm_conn *c = (cm_conn *)calloc(1, sizeof(cm_conn));
      unsigned char *buf = (unsigned char *)malloc(64 * 1024);
      if (c == NULL || buf == NULL) {
        free(c);
        free(buf);
        close(fd);
        return -(int64_t)ENOMEM;
      }
      c->fd = fd;
      c->buf = buf;
      return (int64_t)(intptr_t)c;
    }
    last = errno;
    close(fd);
    int64_t now = cm_now_ms();
    if (last != ENOENT && last != ECONNREFUSED && last != EAGAIN &&
        last != EWOULDBLOCK) {
      return -(int64_t)last;
    }
    if (now >= deadline) return -(int64_t)CM_IPC_ERR_TIMEOUT;
    int32_t remain = (int32_t)(deadline - now);
    cm_sleep_ms(remain < 25 ? remain : 25);
  }
}

/* ------------------------------------------------------------------ */
/* read_line / write_line                                              */
/* ------------------------------------------------------------------ */

static moonbit_bytes_t cm_blob(int32_t status, const unsigned char *data,
                               int32_t len) {
  if (len < 0) len = 0;
  int32_t total = 4 + len;
  moonbit_bytes_t out = moonbit_make_bytes(total, 0);
  memcpy(out, &status, 4);
  if (len > 0 && data != NULL) {
    memcpy((unsigned char *)out + 4, data, (size_t)len);
  }
  return out;
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_blob_status(moonbit_bytes_t b) {
  int32_t status = 0;
  if (b != NULL && Moonbit_array_length(b) >= 4) memcpy(&status, b, 4);
  return status;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_blob_payload(moonbit_bytes_t b) {
  int32_t n = cm_len(b);
  int32_t len = n > 4 ? n - 4 : 0;
  moonbit_bytes_t out = moonbit_make_bytes(len, 0);
  if (len > 0) memcpy(out, (const unsigned char *)b + 4, (size_t)len);
  return out;
}

static int cm_line_append(unsigned char **line, size_t *len, size_t *cap,
                          const unsigned char *src, size_t n) {
  if (n == 0) return 1;
  if (*len + n > *cap) {
    size_t ncap = *cap != 0 ? *cap : 4096;
    while (ncap < *len + n) {
      if (ncap >= CM_IPC_MAX_LINE) {
        ncap = CM_IPC_MAX_LINE;
        break;
      }
      ncap *= 2;
    }
    if (ncap < *len + n) return 0;
    unsigned char *p = (unsigned char *)realloc(*line, ncap);
    if (p == NULL) return 0;
    *line = p;
    *cap = ncap;
  }
  memcpy(*line + *len, src, n);
  *len += n;
  return 1;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_read_line(int64_t ch) {
  cm_conn *c = (cm_conn *)(intptr_t)ch;
  if (c == NULL || c->fd < 0 || c->buf == NULL) {
    return cm_blob(-EINVAL, NULL, 0);
  }
  unsigned char *line = NULL;
  size_t line_len = 0;
  size_t line_cap = 0;
  int overflow = 0;
  int have_any = 0;
  for (;;) {
    unsigned char *nl = NULL;
    for (size_t i = 0; i < c->len; i++) {
      if (c->buf[i] == '\n') {
        nl = c->buf + i;
        break;
      }
    }
    if (nl != NULL) {
      size_t take = (size_t)(nl - c->buf);
      if (take > 0) {
        have_any = 1;
        if (!overflow) {
          if (line_len + take > CM_IPC_MAX_LINE) {
            overflow = 1;
          } else if (!cm_line_append(&line, &line_len, &line_cap, c->buf, take)) {
            free(line);
            return cm_blob(-ENOMEM, NULL, 0);
          }
        }
      }
      size_t remain = c->len - take - 1;
      if (remain > 0) memmove(c->buf, nl + 1, remain);
      c->len = remain;
      if (overflow) {
        free(line);
        return cm_blob(-CM_IPC_ERR_LINE_TOO_LONG, NULL, 0);
      }
      if (line_len > 0 && line[line_len - 1] == '\r') line_len--;
      moonbit_bytes_t out = cm_blob(0, line, (int32_t)line_len);
      free(line);
      return out;
    }
    if (c->len > 0) {
      have_any = 1;
      if (!overflow) {
        if (line_len + c->len > CM_IPC_MAX_LINE) {
          overflow = 1;
        } else if (!cm_line_append(&line, &line_len, &line_cap, c->buf, c->len)) {
          free(line);
          return cm_blob(-ENOMEM, NULL, 0);
        }
      }
      c->len = 0;
    }
    if (c->eof) {
      if (!have_any && !overflow) {
        free(line);
        return cm_blob(1, NULL, 0);
      }
      if (overflow) {
        free(line);
        return cm_blob(-CM_IPC_ERR_LINE_TOO_LONG, NULL, 0);
      }
      if (line_len > 0 && line[line_len - 1] == '\r') line_len--;
      moonbit_bytes_t out = cm_blob(0, line, (int32_t)line_len);
      free(line);
      return out;
    }
    ssize_t n = read(c->fd, c->buf, 64 * 1024);
    if (n < 0) {
      if (errno == EINTR) continue;
      if (errno == ECONNRESET || errno == EPIPE || errno == ENOTCONN) {
        c->eof = 1;
        continue;
      }
      free(line);
      return cm_blob(-errno, NULL, 0);
    }
    if (n == 0) {
      c->eof = 1;
      continue;
    }
    c->len = (size_t)n;
  }
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_write_line(int64_t ch, moonbit_bytes_t line) {
  cm_conn *c = (cm_conn *)(intptr_t)ch;
  if (c == NULL || c->fd < 0) return EINVAL;
  int32_t n = cm_len(line);
  if (n > CM_IPC_MAX_LINE) return CM_IPC_ERR_LINE_TOO_LONG;
  const unsigned char *p = (const unsigned char *)line;
  for (int32_t i = 0; i < n; i++) {
    if (p[i] == '\n') return CM_IPC_ERR_EMBEDDED_NEWLINE;
  }
  int32_t total = n + 1;
  unsigned char *buf = (unsigned char *)malloc((size_t)total);
  if (buf == NULL) return ENOMEM;
  if (n > 0) memcpy(buf, p, (size_t)n);
  buf[n] = '\n';
  int rc = cm_write_all(c->fd, buf, (size_t)total);
  free(buf);
  return rc;
}

MOONBIT_FFI_EXPORT int64_t cm_ipc_conn_pipe(int64_t ch) {
  cm_conn *c = (cm_conn *)(intptr_t)ch;
  if (c == NULL) return 0;
  return (int64_t)c->fd;
}

/* Close this process's descriptor without shutting down the connection, so
 * a forked worker that inherited the socket can keep writing the response. */
MOONBIT_FFI_EXPORT void cm_ipc_conn_detach(int64_t ch) {
  cm_conn *c = (cm_conn *)(intptr_t)ch;
  if (c == NULL) return;
  if (c->fd >= 0) close(c->fd);
  free(c->buf);
  free(c);
}

MOONBIT_FFI_EXPORT void cm_ipc_conn_close(int64_t ch) {
  cm_conn *c = (cm_conn *)(intptr_t)ch;
  if (c == NULL) return;
  if (c->fd >= 0) close(c->fd);
  free(c->buf);
  free(c);
}

/* ------------------------------------------------------------------ */
/* directories                                                         */
/* ------------------------------------------------------------------ */

MOONBIT_FFI_EXPORT int32_t cm_ipc_ensure_dir(moonbit_bytes_t path_b) {
  int32_t n = cm_len(path_b);
  if (n <= 0) return EINVAL;
  char *path = cm_dup_bytes((const char *)path_b, n);
  if (path == NULL) return ENOMEM;
  int rc = cm_mkdir_p(path, 0700);
  free(path);
  return rc;
}

/* ------------------------------------------------------------------ */
/* detached spawn and POSIX shell quoting                              */
/* ------------------------------------------------------------------ */

static int cm_is_suffix_space(unsigned char c) {
  return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

/* Split a command suffix using POSIX shell word rules for quoting and
 * backslash escapes. This is not a full shell: no expansion, globbing,
 * redirection, or operators are interpreted. */
static int cm_split_suffix(const char *suffix, char ***out_argv,
                           int *out_argc) {
  size_t cap = 8;
  int argc = 0;
  char **argv = (char **)calloc(cap, sizeof(char *));
  if (argv == NULL) return ENOMEM;
  const char *p = suffix;
  while (*p != '\0') {
    while (*p != '\0' && cm_is_suffix_space((unsigned char)*p)) p++;
    if (*p == '\0') break;
    size_t buf_cap = 64, buf_len = 0;
    char *word = (char *)malloc(buf_cap);
    if (word == NULL) goto oom;
    int quote = 0;
    while (*p != '\0') {
      unsigned char c = (unsigned char)*p;
      if (quote == 0 && cm_is_suffix_space(c)) break;
      if (buf_len + 2 > buf_cap) {
        size_t next = buf_cap * 2;
        char *grown = (char *)realloc(word, next);
        if (grown == NULL) {
          free(word);
          goto oom;
        }
        word = grown;
        buf_cap = next;
      }
      if (quote == 0) {
        if (c == '\'') {
          quote = 1;
          p++;
        } else if (c == '"') {
          quote = 2;
          p++;
        } else if (c == '\\' && p[1] != '\0') {
          word[buf_len++] = p[1];
          p += 2;
        } else {
          word[buf_len++] = (char)c;
          p++;
        }
      } else if (quote == 1) {
        if (c == '\'') {
          quote = 0;
          p++;
        } else {
          word[buf_len++] = (char)c;
          p++;
        }
      } else {
        if (c == '"') {
          quote = 0;
          p++;
        } else if (c == '\\' && (p[1] == '"' || p[1] == '\\' || p[1] == '$' ||
                                  p[1] == '`' || p[1] == '\n')) {
          word[buf_len++] = p[1];
          p += 2;
        } else {
          word[buf_len++] = (char)c;
          p++;
        }
      }
    }
    if (quote != 0) {
      free(word);
      for (int i = 0; i < argc; i++) free(argv[i]);
      free(argv);
      return EINVAL;
    }
    word[buf_len] = '\0';
    if ((size_t)argc == cap) {
      size_t next = cap * 2;
      char **grown = (char **)realloc(argv, next * sizeof(char *));
      if (grown == NULL) {
        free(word);
        goto oom;
      }
      argv = grown;
      cap = next;
    }
    argv[argc++] = word;
  }
  *out_argv = argv;
  *out_argc = argc;
  return 0;
oom:
  for (int i = 0; i < argc; i++) free(argv[i]);
  free(argv);
  return ENOMEM;
}

static void cm_close_fds_except(int keep) {
  long max_fd = sysconf(_SC_OPEN_MAX);
  if (max_fd < 0 || max_fd > 65536) max_fd = 4096;
  for (int fd = 3; fd < max_fd; fd++) {
    if (fd != keep) close(fd);
  }
}

static int cm_spawn_exec(const char *exe, char **argv) {
  int errpipe[2];
  if (pipe(errpipe) != 0) return errno;
  int flags = fcntl(errpipe[1], F_GETFD);
  if (flags >= 0) fcntl(errpipe[1], F_SETFD, flags | FD_CLOEXEC);
  pid_t first = fork();
  if (first < 0) {
    int e = errno;
    close(errpipe[0]);
    close(errpipe[1]);
    return e;
  }
  if (first == 0) {
    close(errpipe[0]);
    if (setsid() < 0) {
      int e = errno;
      write(errpipe[1], &e, sizeof(e));
      _exit(127);
    }
    pid_t second = fork();
    if (second < 0) {
      int e = errno;
      write(errpipe[1], &e, sizeof(e));
      _exit(127);
    }
    if (second > 0) _exit(0);
    int devnull = open("/dev/null", O_RDWR);
    if (devnull >= 0) {
      dup2(devnull, STDIN_FILENO);
      dup2(devnull, STDOUT_FILENO);
      dup2(devnull, STDERR_FILENO);
      if (devnull > STDERR_FILENO) close(devnull);
    }
    cm_close_fds_except(errpipe[1]);
    execv(exe, argv);
    int e = errno;
    write(errpipe[1], &e, sizeof(e));
    _exit(127);
  }
  close(errpipe[1]);
  int status = 0;
  while (waitpid(first, &status, 0) < 0 && errno == EINTR) {
  }
  int e = 0;
  ssize_t n;
  do {
    n = read(errpipe[0], &e, sizeof(e));
  } while (n < 0 && errno == EINTR);
  close(errpipe[0]);
  if (n == (ssize_t)sizeof(e)) return e;
  return 0;
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_spawn_detached(moonbit_bytes_t exe_b,
                                                 moonbit_bytes_t suffix_b) {
  int32_t en = cm_len(exe_b);
  int32_t sn = cm_len(suffix_b);
  if (en <= 0) return EINVAL;
  char *exe = cm_dup_bytes((const char *)exe_b, en);
  char *suffix = cm_dup_bytes((const char *)suffix_b, sn);
  if (exe == NULL || suffix == NULL) {
    free(exe);
    free(suffix);
    return ENOMEM;
  }
  char **args = NULL;
  int argc = 0;
  int rc = cm_split_suffix(suffix, &args, &argc);
  if (rc != 0) {
    free(exe);
    free(suffix);
    return rc;
  }
  char **argv = (char **)calloc((size_t)argc + 2, sizeof(char *));
  if (argv == NULL) {
    for (int i = 0; i < argc; i++) free(args[i]);
    free(args);
    free(exe);
    free(suffix);
    return ENOMEM;
  }
  argv[0] = exe;
  for (int i = 0; i < argc; i++) argv[i + 1] = args[i];
  argv[argc + 1] = NULL;
  rc = cm_spawn_exec(exe, argv);
  free(argv);
  for (int i = 0; i < argc; i++) free(args[i]);
  free(args);
  free(exe);
  free(suffix);
  return rc;
}

#endif /* _WIN32 / POSIX */
