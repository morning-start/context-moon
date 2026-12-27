#include <moonbit.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif
#endif

#ifdef _WIN32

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

#else /* POSIX */

static char *cm_daemon_dup_bytes(const char *src, int32_t n) {
  if (n < 0) return NULL;
  char *out = (char *)malloc((size_t)n + 1);
  if (out == NULL) return NULL;
  if (n > 0) memcpy(out, src, (size_t)n);
  out[n] = '\0';
  return out;
}

static int cm_daemon_write_all(int fd, const char *data, size_t len) {
  size_t off = 0;
  while (off < len) {
    ssize_t n = write(fd, data + off, len - off);
    if (n < 0) {
      if (errno == EINTR) continue;
      return errno;
    }
    if (n == 0) return EIO;
    off += (size_t)n;
  }
  return 0;
}

MOONBIT_FFI_EXPORT void cm_daemon_append(moonbit_bytes_t path,
                                         moonbit_bytes_t text) {
  int32_t plen = Moonbit_array_length(path);
  char *p = cm_daemon_dup_bytes((const char *)path, plen);
  if (p == NULL) return;
  int fd = open(p, O_WRONLY | O_CREAT | O_APPEND, 0600);
  free(p);
  if (fd < 0) return;
  cm_daemon_write_all(fd, (const char *)text, (size_t)Moonbit_array_length(text));
  char nl = '\n';
  cm_daemon_write_all(fd, &nl, 1);
  close(fd);
}

MOONBIT_FFI_EXPORT int64_t cm_daemon_file_size(moonbit_bytes_t path) {
  int32_t plen = Moonbit_array_length(path);
  char *p = cm_daemon_dup_bytes((const char *)path, plen);
  if (p == NULL) return -1;
  struct stat st;
  int64_t result = -1;
  if (stat(p, &st) == 0 && S_ISREG(st.st_mode)) {
    result = (int64_t)st.st_size;
  }
  free(p);
  return result;
}

static pthread_mutex_t g_idle_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_t g_idle_thread;
static int g_idle_started = 0;
static int g_idle_active = 0;
static int64_t g_idle_ms = 0;
static int64_t g_idle_last = 0;

static int64_t cm_monotonic_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void *cm_idle_watchdog(void *unused) {
  (void)unused;
  for (;;) {
    struct timespec pause = { 0, 100000000L };
    nanosleep(&pause, NULL);
    pthread_mutex_lock(&g_idle_mutex);
    int64_t idle = g_idle_ms;
    int64_t last = g_idle_last;
    int active = g_idle_active;
    pthread_mutex_unlock(&g_idle_mutex);
    if (idle > 0 && active == 0 && last != 0 &&
        cm_monotonic_ms() - last >= idle) {
      _exit(0);
    }
  }
  return NULL;
}

MOONBIT_FFI_EXPORT void cm_daemon_idle_start(int32_t ms) {
  pthread_mutex_lock(&g_idle_mutex);
  g_idle_ms = ms;
  g_idle_last = cm_monotonic_ms();
  int start = ms > 0 && !g_idle_started;
  if (start) g_idle_started = 1;
  pthread_mutex_unlock(&g_idle_mutex);
  if (start) {
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    if (pthread_create(&g_idle_thread, &attr, cm_idle_watchdog, NULL) != 0) {
      pthread_mutex_lock(&g_idle_mutex);
      g_idle_started = 0;
      pthread_mutex_unlock(&g_idle_mutex);
    }
    pthread_attr_destroy(&attr);
  }
}

MOONBIT_FFI_EXPORT void cm_daemon_idle_enter(void) {
  pthread_mutex_lock(&g_idle_mutex);
  g_idle_active++;
  g_idle_last = cm_monotonic_ms();
  pthread_mutex_unlock(&g_idle_mutex);
}

MOONBIT_FFI_EXPORT void cm_daemon_idle_leave(void) {
  pthread_mutex_lock(&g_idle_mutex);
  g_idle_last = cm_monotonic_ms();
  if (g_idle_active > 0) g_idle_active--;
  pthread_mutex_unlock(&g_idle_mutex);
}

MOONBIT_FFI_EXPORT void cm_daemon_write_file(moonbit_bytes_t path,
                                             moonbit_bytes_t text) {
  int32_t plen = Moonbit_array_length(path);
  char *p = cm_daemon_dup_bytes((const char *)path, plen);
  if (p == NULL) return;
  int fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0600);
  free(p);
  if (fd < 0) return;
  cm_daemon_write_all(fd, (const char *)text, (size_t)Moonbit_array_length(text));
  close(fd);
}

/* Resolve this executable without relying on argv, which may be relative. */
static int cm_daemon_exe_path(char *out, size_t cap) {
#if defined(__APPLE__)
  uint32_t size = (uint32_t)cap;
  if (_NSGetExecutablePath(out, &size) == 0) return 0;
  return ENAMETOOLONG;
#else
  ssize_t n = readlink("/proc/self/exe", out, cap - 1);
  if (n < 0) return errno;
  if ((size_t)n >= cap - 1) return ENAMETOOLONG;
  out[n] = '\0';
  return 0;
#endif
}

static void cm_daemon_close_fds_except(int keep) {
  long max_fd = sysconf(_SC_OPEN_MAX);
  if (max_fd < 0 || max_fd > 65536) max_fd = 4096;
  for (int fd = 3; fd < max_fd; fd++) {
    if (fd != keep) close(fd);
  }
}

/* Hand an already-read tool.call request to a short-lived worker process that
 * writes the response directly to the client's socket. The worker is
 * double-forked so it is reparented and does not leave a zombie in the daemon.
 * Returned failures are stage * 100000 + errno for daemon log diagnosis. */
MOONBIT_FFI_EXPORT int32_t cm_daemon_spawn_worker(int64_t conn_handle,
                                                  moonbit_bytes_t request) {
  if (conn_handle <= 0) return 100000 + EINVAL;
  char exe[PATH_MAX];
  int rc = cm_daemon_exe_path(exe, sizeof(exe));
  if (rc != 0) return 300000 + rc;

  char tmp[] = "/tmp/context-moon-worker-XXXXXX";
  int req_fd = mkstemp(tmp);
  if (req_fd < 0) return 100000 + errno;
  unlink(tmp);
  int32_t rlen = Moonbit_array_length(request);
  rc = cm_daemon_write_all(req_fd, (const char *)request, (size_t)rlen);
  if (rc == 0) {
    char nl = '\n';
    rc = cm_daemon_write_all(req_fd, &nl, 1);
  }
  if (rc == 0 && lseek(req_fd, 0, SEEK_SET) < 0) rc = errno;
  if (rc != 0) {
    close(req_fd);
    return 100000 + rc;
  }

  int errpipe[2];
  if (pipe(errpipe) != 0) {
    rc = errno;
    close(req_fd);
    return 200000 + rc;
  }
  int flags = fcntl(errpipe[1], F_GETFD);
  if (flags >= 0) fcntl(errpipe[1], F_SETFD, flags | FD_CLOEXEC);
  pid_t first = fork();
  if (first < 0) {
    rc = errno;
    close(errpipe[0]);
    close(errpipe[1]);
    close(req_fd);
    return 200000 + rc;
  }
  if (first == 0) {
    close(errpipe[0]);
    if (setsid() < 0) {
      int e = errno;
      ssize_t ignored = write(errpipe[1], &e, sizeof(e));
      (void)ignored;
      _exit(127);
    }
    pid_t second = fork();
    if (second < 0) {
      int e = errno;
      ssize_t ignored = write(errpipe[1], &e, sizeof(e));
      (void)ignored;
      _exit(127);
    }
    if (second > 0) _exit(0);
    if (dup2(req_fd, STDIN_FILENO) < 0 ||
        dup2((int)conn_handle, STDOUT_FILENO) < 0) {
      int e = errno;
      ssize_t ignored = write(errpipe[1], &e, sizeof(e));
      (void)ignored;
      _exit(127);
    }
    int devnull = open("/dev/null", O_WRONLY);
    if (devnull >= 0) {
      dup2(devnull, STDERR_FILENO);
      if (devnull > STDERR_FILENO) close(devnull);
    }
    cm_daemon_close_fds_except(errpipe[1]);
    char *argv[3];
    argv[0] = exe;
    argv[1] = "__exec-worker";
    argv[2] = NULL;
    execv(exe, argv);
    int e = errno;
    write(errpipe[1], &e, sizeof(e));
    _exit(127);
  }
  close(errpipe[1]);
  close(req_fd);
  int status = 0;
  while (waitpid(first, &status, 0) < 0 && errno == EINTR) {
  }
  int err = 0;
  ssize_t n;
  do {
    n = read(errpipe[0], &err, sizeof(err));
  } while (n < 0 && errno == EINTR);
  close(errpipe[0]);
  if (n == (ssize_t)sizeof(err)) return 400000 + err;
  return 0;
}

#endif /* _WIN32 / POSIX */
