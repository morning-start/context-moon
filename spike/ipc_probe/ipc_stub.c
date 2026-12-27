#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0601
#include <windows.h>
#ifdef _MSC_VER
#pragma comment(lib, "advapi32.lib")
#endif
#include <sddl.h>
#include <moonbit.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef PIPE_REJECT_REMOTE_CLIENTS
#define PIPE_REJECT_REMOTE_CLIENTS 0x00000008
#endif

#ifndef FILE_FLAG_FIRST_PIPE_INSTANCE
#define FILE_FLAG_FIRST_PIPE_INSTANCE 0x00080000
#endif

#define CM_PIPE_MAX_INSTANCES 16
#define CM_LINE_CAP 1024
#define CM_NAME_CAP 256

static HANDLE g_mutex = NULL;
static volatile LONG g_shutdown = 0;
static volatile LONG g_active_handlers = 0;
static volatile LONG g_conn_seq = 0;
static HANDLE g_handlers_done = NULL;
static int32_t g_last_error = 0;

/* ------------------------------------------------------------------ */
/* small helpers                                                       */
/* ------------------------------------------------------------------ */

static int cm_bytes_to_cstr(moonbit_bytes_t b, char *out, size_t cap) {
  int32_t n = Moonbit_array_length(b);
  if (n < 0 || (size_t)n + 1 > cap) return 0;
  if (n > 0) memcpy(out, b, (size_t)n);
  out[n] = 0;
  return 1;
}

static moonbit_bytes_t cm_cstr_to_bytes(const char *s) {
  size_t n = s == NULL ? 0 : strlen(s);
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)n, 0);
  if (n > 0) memcpy(out, s, n);
  return out;
}

static void cm_sanitize(const char *in, char *out, size_t cap) {
  size_t j = 0;
  for (size_t i = 0; in[i] != 0 && j + 1 < cap; i++) {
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

static void cm_username(char *out, size_t cap) {
  char raw[128];
  DWORD n = (DWORD)sizeof(raw);
  if (!GetUserNameA(raw, &n)) {
    snprintf(raw, sizeof(raw), "unknown");
  }
  cm_sanitize(raw, out, cap);
}

static int cm_bytes_copy(moonbit_bytes_t b, char *out, size_t cap) {
  int32_t n = Moonbit_array_length(b);
  if (n < 0 || (size_t)n + 1 > cap) return 0;
  if (n > 0) memcpy(out, b, (size_t)n);
  out[n] = 0;
  return 1;
}

/* Builds "D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;<current-user-SID>)".
   The DACL is protected (P) so no inherited ACEs (Everyone, etc.) apply;
   only the current user, SYSTEM and Administrators get access. */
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
    return (int)e;
  }
  CloseHandle(tok);
  LPSTR sid_str = NULL;
  if (!ConvertSidToStringSidA(tu->User.Sid, &sid_str)) {
    DWORD e = GetLastError();
    free(tu);
    return (int)e;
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
/* derived names                                                       */
/* ------------------------------------------------------------------ */

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_ipc_pipe_name(moonbit_bytes_t key_b) {
  char key_raw[128];
  char key[64];
  char user[128];
  char name[CM_NAME_CAP];
  cm_username(user, sizeof(user));
  if (!cm_bytes_copy(key_b, key_raw, sizeof(key_raw))) {
    snprintf(key_raw, sizeof(key_raw), "unknown");
  }
  cm_sanitize(key_raw, key, sizeof(key));
  snprintf(name, sizeof(name), "\\\\.\\pipe\\context-moon-%s-%s",
           user, key);
  return cm_cstr_to_bytes(name);
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_ipc_mutex_name(moonbit_bytes_t key_b) {
  char key_raw[128];
  char key[64];
  char user[128];
  char name[CM_NAME_CAP];
  cm_username(user, sizeof(user));
  if (!cm_bytes_copy(key_b, key_raw, sizeof(key_raw))) {
    snprintf(key_raw, sizeof(key_raw), "unknown");
  }
  cm_sanitize(key_raw, key, sizeof(key));
  snprintf(name, sizeof(name), "Local\\context-moon-%s-%s-singleton",
           user, key);
  return cm_cstr_to_bytes(name);
}

/* ------------------------------------------------------------------ */
/* single-instance lock                                                */
/* ------------------------------------------------------------------ */

MOONBIT_FFI_EXPORT
int32_t cm_ipc_lock_acquire(moonbit_bytes_t name_b) {
  char name[CM_NAME_CAP];
  if (!cm_bytes_to_cstr(name_b, name, sizeof(name))) return -(int32_t)ERROR_INVALID_NAME;
  SECURITY_ATTRIBUTES sa;
  PSECURITY_DESCRIPTOR sd = NULL;
  int rc = cm_make_user_sa(&sa, &sd);
  if (rc != 0) return -(int32_t)rc;
  HANDLE m = CreateMutexA(&sa, FALSE, name);
  DWORD e = GetLastError();
  LocalFree(sd);
  if (m == NULL) return -(int32_t)(e != 0 ? e : ERROR_INVALID_HANDLE);
  if (e == ERROR_ALREADY_EXISTS) {
    CloseHandle(m);
    return 1;
  }
  g_mutex = m;
  return 0;
}

MOONBIT_FFI_EXPORT
void cm_ipc_lock_release() {
  if (g_mutex != NULL) {
    ReleaseMutex(g_mutex);
    CloseHandle(g_mutex);
    g_mutex = NULL;
  }
}

/* ------------------------------------------------------------------ */
/* server                                                              */
/* ------------------------------------------------------------------ */

static HANDLE cm_create_pipe(const char *pipe_name, int first, int *out_err) {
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
  HANDLE h = CreateNamedPipeA(pipe_name, open_mode, pipe_mode,
                              CM_PIPE_MAX_INSTANCES, 4096, 4096, 0, &sa);
  DWORD e = GetLastError();
  if (h == INVALID_HANDLE_VALUE) *out_err = (int)e;
  LocalFree(sd);
  return h;
}

static int cm_write_all(HANDLE h, const char *buf, int len) {
  int off = 0;
  while (off < len) {
    DWORD n = 0;
    if (!WriteFile(h, buf + off, (DWORD)(len - off), &n, NULL) || n == 0) {
      return 0;
    }
    off += (int)n;
  }
  return 1;
}

/* Reads one \n-terminated line. Returns 1 if a line was read, 0 on EOF. */
static int cm_read_line(HANDLE h, char *buf, int cap, int *out_len) {
  int len = 0;
  for (;;) {
    char c = 0;
    DWORD n = 0;
    if (!ReadFile(h, &c, 1, &n, NULL) || n == 0) {
      if (len > 0) {
        buf[len] = 0;
        *out_len = len;
        return 1;
      }
      return 0;
    }
    if (c == '\n') {
      buf[len] = 0;
      *out_len = len;
      return 1;
    }
    if (c == '\r') continue;
    if (len < cap - 1) buf[len++] = c;
  }
}

typedef struct {
  HANDLE pipe;
  long id;
  char pipe_name[CM_NAME_CAP];
} cm_conn_arg;

static DWORD WINAPI cm_conn_thread(LPVOID p) {
  cm_conn_arg *a = (cm_conn_arg *)p;
  HANDLE pipe = a->pipe;
  long id = a->id;
  printf("CONN %ld OPEN\n", id);
  fflush(stdout);
  char line[CM_LINE_CAP];
  for (;;) {
    int len = 0;
    if (!cm_read_line(pipe, line, (int)sizeof(line), &len)) {
      printf("CONN %ld EOF\n", id);
      fflush(stdout);
      break;
    }
    printf("CONN %ld RECV %s\n", id, line);
    fflush(stdout);
    if (strcmp(line, "shutdown") == 0) {
      char text[CM_LINE_CAP];
      snprintf(text, sizeof(text), "bye");
      printf("CONN %ld SEND %s\n", id, text);
      fflush(stdout);
      char out[CM_LINE_CAP + 8];
      int out_len = snprintf(out, sizeof(out), "%s\n", text);
      cm_write_all(pipe, out, out_len);
      FlushFileBuffers(pipe);
      InterlockedExchange(&g_shutdown, 1);
      /* Wake the accept loop, which is blocked in ConnectNamedPipe. */
      for (int i = 0; i < 300; i++) {
        HANDLE wake = CreateFileA(a->pipe_name, GENERIC_READ | GENERIC_WRITE,
                                  0, NULL, OPEN_EXISTING, 0, NULL);
        if (wake != INVALID_HANDLE_VALUE) {
          CloseHandle(wake);
          break;
        }
        Sleep(10);
      }
      break;
    }
    char text[CM_LINE_CAP];
    if (strncmp(line, "ping ", 5) == 0) {
      snprintf(text, sizeof(text), "pong %s", line + 5);
    } else if (strcmp(line, "ping") == 0) {
      snprintf(text, sizeof(text), "pong");
    } else {
      snprintf(text, sizeof(text), "err unknown");
    }
    printf("CONN %ld SEND %s\n", id, text);
    fflush(stdout);
    char out[CM_LINE_CAP + 8];
    int out_len = snprintf(out, sizeof(out), "%s\n", text);
    cm_write_all(pipe, out, out_len);
  }
  FlushFileBuffers(pipe);
  DisconnectNamedPipe(pipe);
  CloseHandle(pipe);
  free(a);
  if (InterlockedDecrement(&g_active_handlers) == 0 && g_shutdown) {
    if (g_handlers_done != NULL) SetEvent(g_handlers_done);
  }
  return 0;
}

MOONBIT_FFI_EXPORT
int32_t cm_ipc_server_run(moonbit_bytes_t pipe_name_b) {
  char pipe_name[CM_NAME_CAP];
  if (!cm_bytes_to_cstr(pipe_name_b, pipe_name, sizeof(pipe_name))) {
    return -(int32_t)ERROR_INVALID_NAME;
  }
  fflush(stdout);
  g_shutdown = 0;
  g_active_handlers = 0;
  g_handlers_done = CreateEventA(NULL, TRUE, FALSE, NULL);
  if (g_handlers_done == NULL) return -(int32_t)GetLastError();
  int err = 0;
  HANDLE pipe = cm_create_pipe(pipe_name, 1, &err);
  if (pipe == INVALID_HANDLE_VALUE) {
    printf("SERVER_ERROR stage=create_pipe code=%d\n", err);
    fflush(stdout);
    CloseHandle(g_handlers_done);
    g_handlers_done = NULL;
    return err != 0 ? err : 1;
  }
  {
    char acl[512];
    if (cm_build_user_sddl(acl, sizeof(acl)) == 0) {
      printf("ACL %s\n", acl);
    }
  }
  printf("LISTENING pipe=%s\n", pipe_name);
  fflush(stdout);
  int result = 0;
  for (;;) {
    if (g_shutdown) {
      DisconnectNamedPipe(pipe);
      CloseHandle(pipe);
      break;
    }
    BOOL connected = ConnectNamedPipe(pipe, NULL);
    if (!connected) {
      DWORD e = GetLastError();
      if (e == ERROR_PIPE_CONNECTED) {
        connected = TRUE;
      } else if (e == ERROR_NO_DATA) {
        DisconnectNamedPipe(pipe);
        CloseHandle(pipe);
        pipe = cm_create_pipe(pipe_name, 0, &err);
        if (pipe == INVALID_HANDLE_VALUE) {
          printf("SERVER_ERROR stage=recreate_pipe code=%d\n", err);
          fflush(stdout);
          result = err != 0 ? err : 1;
          break;
        }
        continue;
      } else {
        printf("ACCEPT_ERROR code=%lu\n", (unsigned long)e);
        fflush(stdout);
        CloseHandle(pipe);
        result = (int)e;
        break;
      }
    }
    if (g_shutdown) {
      DisconnectNamedPipe(pipe);
      CloseHandle(pipe);
      break;
    }
    cm_conn_arg *arg = (cm_conn_arg *)malloc(sizeof(cm_conn_arg));
    if (arg == NULL) {
      CloseHandle(pipe);
      result = (int)ERROR_NOT_ENOUGH_MEMORY;
      break;
    }
    arg->pipe = pipe;
    arg->id = InterlockedIncrement(&g_conn_seq);
    snprintf(arg->pipe_name, sizeof(arg->pipe_name), "%s", pipe_name);
    InterlockedIncrement(&g_active_handlers);
    HANDLE th = CreateThread(NULL, 0, cm_conn_thread, arg, 0, NULL);
    if (th == NULL) {
      DWORD e = GetLastError();
      InterlockedDecrement(&g_active_handlers);
      CloseHandle(pipe);
      free(arg);
      printf("SERVER_ERROR stage=spawn_thread code=%lu\n", (unsigned long)e);
      fflush(stdout);
      result = (int)e;
      break;
    }
    CloseHandle(th);
    pipe = cm_create_pipe(pipe_name, 0, &err);
    if (pipe == INVALID_HANDLE_VALUE) {
      printf("SERVER_ERROR stage=next_pipe code=%d\n", err);
      fflush(stdout);
      result = err != 0 ? err : 1;
      break;
    }
  }
  WaitForSingleObject(g_handlers_done, 5000);
  CloseHandle(g_handlers_done);
  g_handlers_done = NULL;
  return result;
}

/* ------------------------------------------------------------------ */
/* client                                                              */
/* ------------------------------------------------------------------ */

MOONBIT_FFI_EXPORT
int64_t cm_ipc_connect(moonbit_bytes_t pipe_name_b) {
  char pipe_name[CM_NAME_CAP];
  g_last_error = 0;
  if (!cm_bytes_to_cstr(pipe_name_b, pipe_name, sizeof(pipe_name))) {
    g_last_error = (int32_t)ERROR_INVALID_NAME;
    return 0;
  }
  for (int attempt = 0; attempt < 4; attempt++) {
    HANDLE h = CreateFileA(pipe_name, GENERIC_READ | GENERIC_WRITE, 0, NULL,
                           OPEN_EXISTING, 0, NULL);
    if (h != INVALID_HANDLE_VALUE) return (int64_t)(intptr_t)h;
    DWORD e = GetLastError();
    if (e == ERROR_PIPE_BUSY) {
      WaitNamedPipeA(pipe_name, 2000);
      continue;
    }
    g_last_error = (int32_t)e;
    return 0;
  }
  g_last_error = (int32_t)ERROR_PIPE_BUSY;
  return 0;
}

MOONBIT_FFI_EXPORT
int32_t cm_ipc_write_line(int64_t handle, moonbit_bytes_t line) {
  HANDLE h = (HANDLE)(intptr_t)handle;
  int32_t n = Moonbit_array_length(line);
  int need_nl = (n == 0) || (((const unsigned char *)line)[n - 1] != '\n');
  char *buf = (char *)malloc((size_t)n + 2);
  if (buf == NULL) {
    g_last_error = (int32_t)ERROR_NOT_ENOUGH_MEMORY;
    return -(int32_t)g_last_error;
  }
  if (n > 0) memcpy(buf, line, (size_t)n);
  int total = n;
  if (need_nl) buf[total++] = '\n';
  int ok = cm_write_all(h, buf, total);
  DWORD e = ok ? 0 : GetLastError();
  free(buf);
  if (!ok) {
    g_last_error = (int32_t)(e != 0 ? e : ERROR_BROKEN_PIPE);
    return -(int32_t)g_last_error;
  }
  g_last_error = 0;
  return 0;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_ipc_read_line(int64_t handle) {
  HANDLE h = (HANDLE)(intptr_t)handle;
  char buf[CM_LINE_CAP];
  int len = 0;
  buf[0] = 0;
  g_last_error = 0;
  if (!cm_read_line(h, buf, (int)sizeof(buf), &len)) {
    DWORD e = GetLastError();
    g_last_error = (int32_t)(e != 0 ? e : ERROR_BROKEN_PIPE);
    len = 0;
  }
  return cm_cstr_to_bytes(buf);
}

MOONBIT_FFI_EXPORT
void cm_ipc_close(int64_t handle) {
  if (handle != 0) CloseHandle((HANDLE)(intptr_t)handle);
}

MOONBIT_FFI_EXPORT
int32_t cm_ipc_last_error() {
  return g_last_error;
}

MOONBIT_FFI_EXPORT
void cm_ipc_sleep_ms(int32_t ms) {
  if (ms > 0) Sleep((DWORD)ms);
}

#else /* POSIX: the historical M0 spike is Windows-only. */

#include <moonbit.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static moonbit_bytes_t cm_empty_bytes(void) {
  return moonbit_make_bytes(0, 0);
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_pipe_name(moonbit_bytes_t key_b) {
  (void)key_b;
  return cm_empty_bytes();
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_mutex_name(moonbit_bytes_t key_b) {
  (void)key_b;
  return cm_empty_bytes();
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_lock_acquire(moonbit_bytes_t name_b) {
  (void)name_b;
  return -ENOSYS;
}

MOONBIT_FFI_EXPORT void cm_ipc_lock_release(void) {}

MOONBIT_FFI_EXPORT int32_t cm_ipc_server_run(moonbit_bytes_t pipe_name_b) {
  (void)pipe_name_b;
  return ENOSYS;
}

MOONBIT_FFI_EXPORT int64_t cm_ipc_connect(moonbit_bytes_t pipe_name_b) {
  (void)pipe_name_b;
  return 0;
}

MOONBIT_FFI_EXPORT int32_t cm_ipc_write_line(int64_t handle,
                                             moonbit_bytes_t line) {
  (void)handle;
  (void)line;
  return -ENOSYS;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_ipc_read_line(int64_t handle) {
  (void)handle;
  return cm_empty_bytes();
}

MOONBIT_FFI_EXPORT void cm_ipc_close(int64_t handle) { (void)handle; }

MOONBIT_FFI_EXPORT int32_t cm_ipc_last_error(void) { return ENOSYS; }

MOONBIT_FFI_EXPORT void cm_ipc_sleep_ms(int32_t ms) {
  if (ms <= 0) return;
  struct timespec pause;
  pause.tv_sec = ms / 1000;
  pause.tv_nsec = (long)(ms % 1000) * 1000000L;
  nanosleep(&pause, NULL);
}

#endif
