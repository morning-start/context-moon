#include <moonbit.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <stdarg.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#include <fcntl.h>
#include <sys/wait.h>
#include <sys/stat.h>
#include <signal.h>
#include <time.h>
#include <errno.h>
#include <paths.h>
#endif

#define CM_EXEC_CAPTURE_CAP (16LL * 1024 * 1024)
#define CM_EXEC_STATUS_OK 0
#define CM_EXEC_STATUS_TIMEOUT 1
#define CM_EXEC_STATUS_ERROR 2
#define CM_EXEC_STATUS_BACKGROUND 3

typedef struct {
  int32_t status;
  int32_t exit_code;
  int32_t pid;
  int32_t truncated;
  char *output;
  int32_t output_len;
  char *error;
} CmExecResult;

static CmExecResult *result_new(void) {
  CmExecResult *r = (CmExecResult *)calloc(1, sizeof(CmExecResult));
  if (r != NULL) {
    r->output = (char *)calloc(1, 1);
    r->error = (char *)calloc(1, 1);
  }
  return r;
}

static void result_error(CmExecResult *r, const char *fmt, ...) {
  char buf[1024];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  free(r->error);
  r->error = (char *)malloc(strlen(buf) + 1);
  if (r->error != NULL) strcpy(r->error, buf);
  r->status = CM_EXEC_STATUS_ERROR;
}

static char *dup_bytes(const char *p, int32_t n) {
  char *s = (char *)malloc((size_t)n + 1);
  if (s == NULL) return NULL;
  if (n > 0) memcpy(s, p, (size_t)n);
  s[n] = '\0';
  return s;
}

/* Split a NUL-separated blob into parts. The blob must be a moonbit Bytes value. */
static char **split_parts(moonbit_bytes_t blob, int32_t *out_count) {
  int32_t n = Moonbit_array_length(blob);
  int32_t count = 0;
  for (int32_t i = 0; i < n; i++) {
    if (blob[i] == 0) count++;
  }
  char **parts = (char **)calloc((size_t)count + 1, sizeof(char *));
  if (parts == NULL) { *out_count = 0; return NULL; }
  int32_t start = 0;
  int32_t idx = 0;
  for (int32_t i = 0; i < n; i++) {
    if (blob[i] == 0) {
      parts[idx++] = dup_bytes((const char *)blob + start, i - start);
      start = i + 1;
    }
  }
  if (start < n) {
    char **grown = (char **)realloc(parts, ((size_t)count + 2) * sizeof(char *));
    if (grown != NULL) {
      parts = grown;
      parts[idx++] = dup_bytes((const char *)blob + start, n - start);
    }
  }
  *out_count = idx;
  return parts;
}

static void free_parts(char **parts, int32_t count) {
  if (parts == NULL) return;
  for (int32_t i = 0; i < count; i++) free(parts[i]);
  free(parts);
}

static char *utf16_to_utf8(const uint16_t *src, int32_t units) {
  int32_t need = 0;
  for (int32_t i = 0; i < units; i++) {
    uint16_t c = src[i];
    if (c == 0) continue;
    if (c < 0x80) need += 1;
    else if (c < 0x800) need += 2;
    else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < units &&
             src[i + 1] >= 0xDC00 && src[i + 1] <= 0xDFFF) {
      need += 4;
      i++;
    } else need += 3;
  }
  char *out = (char *)malloc((size_t)need + 1);
  if (out == NULL) return NULL;
  int32_t w = 0;
  for (int32_t i = 0; i < units; i++) {
    uint32_t cp = src[i];
    if (cp == 0) continue;
    if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < units &&
        src[i + 1] >= 0xDC00 && src[i + 1] <= 0xDFFF) {
      cp = 0x10000 + ((cp - 0xD800) << 10) + (src[i + 1] - 0xDC00);
      i++;
    } else if (cp >= 0xD800 && cp <= 0xDFFF) {
      cp = 0xFFFD;
    }
    if (cp < 0x80) out[w++] = (char)cp;
    else if (cp < 0x800) {
      out[w++] = (char)(0xC0 | (cp >> 6));
      out[w++] = (char)(0x80 | (cp & 0x3F));
    } else if (cp < 0x10000) {
      out[w++] = (char)(0xE0 | (cp >> 12));
      out[w++] = (char)(0x80 | ((cp >> 6) & 0x3F));
      out[w++] = (char)(0x80 | (cp & 0x3F));
    } else {
      out[w++] = (char)(0xF0 | (cp >> 18));
      out[w++] = (char)(0x80 | ((cp >> 12) & 0x3F));
      out[w++] = (char)(0x80 | ((cp >> 6) & 0x3F));
      out[w++] = (char)(0x80 | (cp & 0x3F));
    }
  }
  out[w] = '\0';
  return out;
}

/* Normalize captured output: strip UTF-8 BOM and decode UTF-16 output from
 * Windows PowerShell when a BOM is present. Returns a newly allocated buffer. */
static char *normalize_output(const char *data, int32_t len, int32_t *out_len) {
  if (len >= 2 && (unsigned char)data[0] == 0xFF && (unsigned char)data[1] == 0xFE) {
    int32_t units = (len - 2) / 2;
    uint16_t *tmp = (uint16_t *)malloc((size_t)units * sizeof(uint16_t) + 2);
    if (tmp == NULL) { *out_len = 0; char *e = (char *)calloc(1, 1); return e; }
    for (int32_t i = 0; i < units; i++) {
      tmp[i] = (uint16_t)((unsigned char)data[2 + i * 2] |
                          ((uint16_t)(unsigned char)data[2 + i * 2 + 1] << 8));
    }
    char *conv = utf16_to_utf8(tmp, units);
    free(tmp);
    if (conv == NULL) { *out_len = 0; return (char *)calloc(1, 1); }
    *out_len = (int32_t)strlen(conv);
    return conv;
  }
  if (len >= 2 && (unsigned char)data[0] == 0xFE && (unsigned char)data[1] == 0xFF) {
    int32_t units = (len - 2) / 2;
    uint16_t *tmp = (uint16_t *)malloc((size_t)units * sizeof(uint16_t) + 2);
    if (tmp == NULL) { *out_len = 0; return (char *)calloc(1, 1); }
    for (int32_t i = 0; i < units; i++) {
      tmp[i] = (uint16_t)((unsigned char)data[2 + i * 2 + 1] |
                          ((uint16_t)(unsigned char)data[2 + i * 2] << 8));
    }
    char *conv = utf16_to_utf8(tmp, units);
    free(tmp);
    if (conv == NULL) { *out_len = 0; return (char *)calloc(1, 1); }
    *out_len = (int32_t)strlen(conv);
    return conv;
  }
  int32_t start = 0;
  if (len >= 3 && (unsigned char)data[0] == 0xEF && (unsigned char)data[1] == 0xBB &&
      (unsigned char)data[2] == 0xBF) {
    start = 3;
  }
  char *out = dup_bytes(data + start, len - start);
  if (out == NULL) out = (char *)calloc(1, 1);
  *out_len = len - start;
  return out;
}

#ifdef _WIN32

static wchar_t *wide_from_utf8(const char *s, int32_t n) {
  if (n < 0) n = (int32_t)strlen(s);
  int wn = MultiByteToWideChar(CP_UTF8, 0, s, n, NULL, 0);
  wchar_t *w = (wchar_t *)malloc(((size_t)wn + 1) * sizeof(wchar_t));
  if (w == NULL) return NULL;
  if (wn > 0) MultiByteToWideChar(CP_UTF8, 0, s, n, w, wn);
  w[wn] = L'\0';
  return w;
}

static char *utf8_from_wide(const wchar_t *w) {
  int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, NULL, 0, NULL, NULL);
  if (n <= 0) return NULL;
  char *s = (char *)malloc((size_t)n);
  if (s == NULL) return NULL;
  WideCharToMultiByte(CP_UTF8, 0, w, -1, s, n, NULL, NULL);
  return s;
}

static wchar_t **wide_parts(moonbit_bytes_t blob, int32_t *out_count) {
  int32_t count = 0;
  char **parts = split_parts(blob, &count);
  if (parts == NULL) { *out_count = 0; return NULL; }
  wchar_t **out = (wchar_t **)calloc((size_t)count + 1, sizeof(wchar_t *));
  if (out == NULL) { free_parts(parts, count); *out_count = 0; return NULL; }
  for (int32_t i = 0; i < count; i++) {
    out[i] = wide_from_utf8(parts[i], -1);
  }
  free_parts(parts, count);
  *out_count = count;
  return out;
}

static void free_wide_parts(wchar_t **parts, int32_t count) {
  if (parts == NULL) return;
  for (int32_t i = 0; i < count; i++) free(parts[i]);
  free(parts);
}

static int wide_name_in(const wchar_t *name, size_t name_len, wchar_t **list, int32_t count) {
  if (list == NULL) return 0;
  for (int32_t i = 0; i < count; i++) {
    if (list[i] != NULL && wcslen(list[i]) == name_len && _wcsnicmp(name, list[i], name_len) == 0) {
      return 1;
    }
  }
  return 0;
}

static int wide_set_name_in(const wchar_t *name, size_t name_len, wchar_t **entries, int32_t count) {
  if (entries == NULL) return 0;
  for (int32_t i = 0; i < count; i++) {
    const wchar_t *entry = entries[i];
    if (entry == NULL) continue;
    const wchar_t *eq = wcschr(entry, L'=');
    size_t entry_len = eq == NULL ? wcslen(entry) : (size_t)(eq - entry);
    if (entry_len == name_len && _wcsnicmp(name, entry, name_len) == 0) return 1;
  }
  return 0;
}

static int wide_stripped(const wchar_t *name, size_t name_len) {
  static const wchar_t *const fixed[] = {
    L"NODE_OPTIONS", L"NODE_REPL_EXTERNAL_MODULE", L"NODE_V8_COVERAGE",
    L"BUN_OPTIONS", L"DENO_OPTIONS"
  };
  for (size_t i = 0; i < sizeof(fixed) / sizeof(fixed[0]); i++) {
    if (wcslen(fixed[i]) == name_len && _wcsnicmp(name, fixed[i], name_len) == 0) return 1;
  }
  if (name_len > 11 && _wcsnicmp(name, L"NODE_", 5) == 0 &&
      _wcsnicmp(name + name_len - 8, L"_OPTIONS", 8) == 0) {
    return 1;
  }
  return 0;
}

static wchar_t *resolve_program_w(const wchar_t *name) {
  if (name == NULL || name[0] == L'\0') return NULL;
  if (wcschr(name, L'\\') != NULL || wcschr(name, L'/') != NULL) {
    DWORD need = GetFullPathNameW(name, 0, NULL, NULL);
    if (need == 0) return NULL;
    wchar_t *full = (wchar_t *)malloc((size_t)need * sizeof(wchar_t));
    if (full == NULL) return NULL;
    DWORD got = GetFullPathNameW(name, need, full, NULL);
    if (got == 0 || got >= need) { free(full); return NULL; }
    DWORD attr = GetFileAttributesW(full);
    if (attr == INVALID_FILE_ATTRIBUTES || (attr & FILE_ATTRIBUTE_DIRECTORY)) {
      free(full);
      return NULL;
    }
    return full;
  }
  const wchar_t *ext = wcschr(name, L'.') != NULL ? NULL : L".exe";
  DWORD need = SearchPathW(NULL, name, ext, 0, NULL, NULL);
  if (need == 0) {
    ext = NULL;
    need = SearchPathW(NULL, name, ext, 0, NULL, NULL);
  }
  if (need == 0) return NULL;
  wchar_t *full = (wchar_t *)malloc((size_t)need * sizeof(wchar_t));
  if (full == NULL) return NULL;
  DWORD got = SearchPathW(NULL, name, ext, need, full, NULL);
  if (got == 0 || got >= need) { free(full); return NULL; }
  return full;
}

static moonbit_bytes_t bytes_from_c(const char *s, int32_t len) {
  moonbit_bytes_t out = moonbit_make_bytes(len, 0);
  if (out != NULL && len > 0) memcpy(out, s, (size_t)len);
  return out;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_exec_which(moonbit_bytes_t program) {
  char *p = dup_bytes((const char *)program, Moonbit_array_length(program));
  if (p == NULL) return moonbit_make_bytes(0, 0);
  wchar_t *w = wide_from_utf8(p, -1);
  free(p);
  if (w == NULL) return moonbit_make_bytes(0, 0);
  wchar_t *resolved = resolve_program_w(w);
  free(w);
  if (resolved == NULL) return moonbit_make_bytes(0, 0);
  char *u = utf8_from_wide(resolved);
  free(resolved);
  if (u == NULL) return moonbit_make_bytes(0, 0);
  moonbit_bytes_t out = bytes_from_c(u, (int32_t)strlen(u));
  free(u);
  return out;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_exec_os(void) {
  return bytes_from_c("windows", 7);
}

MOONBIT_FFI_EXPORT int32_t cm_exec_path_exists(moonbit_bytes_t path) {
  char *p = dup_bytes((const char *)path, Moonbit_array_length(path));
  if (p == NULL) return 0;
  wchar_t *w = wide_from_utf8(p, -1);
  free(p);
  if (w == NULL) return 0;
  DWORD attr = GetFileAttributesW(w);
  free(w);
  return attr != INVALID_FILE_ATTRIBUTES ? 1 : 0;
}

static wchar_t *git_bash_path(void) {
  const wchar_t *names[] = { L"git.exe", L"git" };
  for (int i = 0; i < 2; i++) {
    wchar_t *git = resolve_program_w(names[i]);
    if (git == NULL) continue;
    /* git.exe usually lives in <Git>/cmd; bash.exe in <Git>/bin. */
    wchar_t *last = wcsrchr(git, L'\\');
    if (last == NULL) last = wcsrchr(git, L'/');
    if (last == NULL) { free(git); continue; }
    *last = L'\0';
    const wchar_t *rels[] = { L"\\..\\bin\\bash.exe", L"\\..\\..\\bin\\bash.exe" };
    for (int j = 0; j < 2; j++) {
      size_t need = wcslen(git) + wcslen(rels[j]) + 1;
      wchar_t *candidate = (wchar_t *)malloc(need * sizeof(wchar_t));
      if (candidate == NULL) continue;
      wcscpy(candidate, git);
      wcscat(candidate, rels[j]);
      DWORD full_need = GetFullPathNameW(candidate, 0, NULL, NULL);
      if (full_need > 0) {
        wchar_t *full = (wchar_t *)malloc((size_t)full_need * sizeof(wchar_t));
        if (full != NULL && GetFullPathNameW(candidate, full_need, full, NULL) != 0) {
          DWORD attr = GetFileAttributesW(full);
          if (attr != INVALID_FILE_ATTRIBUTES && !(attr & FILE_ATTRIBUTE_DIRECTORY)) {
            free(candidate);
            free(git);
            return full;
          }
        }
        free(full);
      }
      free(candidate);
    }
    free(git);
  }
  return NULL;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_exec_git_bash(void) {
  wchar_t *b = git_bash_path();
  if (b == NULL) return moonbit_make_bytes(0, 0);
  char *u = utf8_from_wide(b);
  free(b);
  if (u == NULL) return moonbit_make_bytes(0, 0);
  moonbit_bytes_t out = bytes_from_c(u, (int32_t)strlen(u));
  free(u);
  return out;
}

typedef struct {
  wchar_t *data;
  size_t len;
  size_t cap;
} WStr;

static void w_init(WStr *s) {
  s->cap = 256;
  s->len = 0;
  s->data = (wchar_t *)malloc(s->cap * sizeof(wchar_t));
  if (s->data != NULL) s->data[0] = L'\0';
}

static void w_reserve(WStr *s, size_t extra) {
  if (s->data == NULL) return;
  if (s->len + extra + 1 <= s->cap) return;
  size_t cap = s->cap;
  while (cap < s->len + extra + 1) cap *= 2;
  wchar_t *grown = (wchar_t *)realloc(s->data, cap * sizeof(wchar_t));
  if (grown == NULL) return;
  s->data = grown;
  s->cap = cap;
}

static void w_append_n(WStr *s, const wchar_t *text, size_t n) {
  w_reserve(s, n);
  if (s->data == NULL) return;
  memcpy(s->data + s->len, text, n * sizeof(wchar_t));
  s->len += n;
  s->data[s->len] = L'\0';
}

static void w_append(WStr *s, const wchar_t *text) {
  w_append_n(s, text, wcslen(text));
}

static void w_append_c(WStr *s, wchar_t c) {
  w_reserve(s, 1);
  if (s->data == NULL) return;
  s->data[s->len++] = c;
  s->data[s->len] = L'\0';
}

static void w_append_quoted(WStr *s, const wchar_t *arg) {
  int need = arg[0] == L'\0';
  for (const wchar_t *p = arg; *p; p++) {
    if (*p == L' ' || *p == L'\t' || *p == L'"') { need = 1; break; }
  }
  if (!need) { w_append(s, arg); return; }
  w_append_c(s, L'"');
  size_t backslashes = 0;
  for (const wchar_t *p = arg; *p; p++) {
    if (*p == L'\\') {
      backslashes++;
    } else if (*p == L'"') {
      for (size_t i = 0; i < backslashes * 2 + 1; i++) w_append_c(s, L'\\');
      w_append_c(s, L'"');
      backslashes = 0;
    } else {
      for (size_t i = 0; i < backslashes; i++) w_append_c(s, L'\\');
      backslashes = 0;
      w_append_c(s, *p);
    }
  }
  for (size_t i = 0; i < backslashes * 2; i++) w_append_c(s, L'\\');
  w_append_c(s, L'"');
}

static void w_free(WStr *s) {
  free(s->data);
  s->data = NULL;
  s->len = 0;
  s->cap = 0;
}

static int create_output_file(wchar_t **out_path, HANDLE *out_handle) {
  wchar_t tmpdir[MAX_PATH + 2];
  DWORD n = GetTempPathW(MAX_PATH + 1, tmpdir);
  if (n == 0 || n > MAX_PATH + 1) return 0;
  static volatile LONG counter = 0;
  for (int attempt = 0; attempt < 64; attempt++) {
    LONG c = InterlockedIncrement(&counter);
    size_t need = wcslen(tmpdir) + 80;
    wchar_t *path = (wchar_t *)malloc(need * sizeof(wchar_t));
    if (path == NULL) return 0;
    _snwprintf(path, need, L"%scm-exec-%lu-%llu-%ld.txt", tmpdir,
               (unsigned long)GetCurrentProcessId(), (unsigned long long)GetTickCount64(), (long)c);
    SECURITY_ATTRIBUTES sa;
    memset(&sa, 0, sizeof(sa));
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;
    HANDLE h = CreateFileW(path, GENERIC_READ | GENERIC_WRITE,
                           FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           &sa, CREATE_NEW, FILE_ATTRIBUTE_TEMPORARY, NULL);
    if (h != INVALID_HANDLE_VALUE) {
      *out_path = path;
      *out_handle = h;
      return 1;
    }
    free(path);
  }
  return 0;
}

static HANDLE open_nul(DWORD access) {
  SECURITY_ATTRIBUTES sa;
  memset(&sa, 0, sizeof(sa));
  sa.nLength = sizeof(sa);
  sa.bInheritHandle = TRUE;
  return CreateFileW(L"NUL", access, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                     OPEN_EXISTING, 0, NULL);
}

/* A short-lived worker process can exit right after answering a background
 * call, so the waiter that removes the temporary script must be a separate
 * detached process (see __exec-reaper). */
static void spawn_background_reaper(int32_t pid, const wchar_t *script_path) {
  wchar_t exe[32768];
  DWORD exe_len = GetModuleFileNameW(NULL, exe, 32768);
  if (exe_len == 0 || exe_len >= 32768) return;
  WStr cmd;
  w_init(&cmd);
  w_append_quoted(&cmd, exe);
  w_append(&cmd, L" __exec-reaper ");
  wchar_t pidbuf[32];
  _snwprintf(pidbuf, 32, L"%ld", (long)pid);
  w_append(&cmd, pidbuf);
  w_append_c(&cmd, L' ');
  w_append_quoted(&cmd, script_path);
  STARTUPINFOW si;
  memset(&si, 0, sizeof(si));
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi;
  memset(&pi, 0, sizeof(pi));
  if (CreateProcessW(exe, cmd.data, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL,
                     &si, &pi)) {
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
  }
  w_free(&cmd);
}

static wchar_t *build_env_block(wchar_t **set_entries, int32_t set_count,
                                wchar_t **unset_names, int32_t unset_count) {
  WStr block;
  w_init(&block);
  int have_pythonutf8 = 0;
  LPWCH env = GetEnvironmentStringsW();
  if (env != NULL) {
    for (wchar_t *e = env; *e != L'\0'; e += wcslen(e) + 1) {
      const wchar_t *eq = wcschr(e, L'=');
      size_t name_len = eq == NULL ? wcslen(e) : (size_t)(eq - e);
      int skip = 0;
      if (name_len > 0) {
        if (wide_stripped(e, name_len)) skip = 1;
        if (wide_name_in(e, name_len, unset_names, unset_count)) skip = 1;
        if (wide_set_name_in(e, name_len, set_entries, set_count)) skip = 1;
        if (name_len == 11 && _wcsnicmp(e, L"PYTHONUTF8", 11) == 0) have_pythonutf8 = 1;
      }
      if (!skip) {
        size_t len = wcslen(e);
        w_append_n(&block, e, len);
        w_append_c(&block, L'\0');
      }
    }
    FreeEnvironmentStringsW(env);
  }
  for (int32_t i = 0; i < set_count; i++) {
    if (set_entries[i] != NULL) {
      w_append(&block, set_entries[i]);
      w_append_c(&block, L'\0');
    }
  }
  if (!have_pythonutf8) {
    w_append(&block, L"PYTHONUTF8=1");
    w_append_c(&block, L'\0');
  }
  w_append_c(&block, L'\0');
  return block.data;
}

static int32_t windows_run(moonbit_bytes_t program_blob, moonbit_bytes_t args_blob,
                           moonbit_bytes_t cwd_blob, moonbit_bytes_t env_set_blob,
                           moonbit_bytes_t env_unset_blob, int32_t timeout_ms,
                           int32_t background, moonbit_bytes_t cleanup_blob,
                           CmExecResult *r) {
  int32_t status = 0;
  char *program_u = dup_bytes((const char *)program_blob, Moonbit_array_length(program_blob));
  char *cwd_u = dup_bytes((const char *)cwd_blob, Moonbit_array_length(cwd_blob));
  if (program_u == NULL || cwd_u == NULL) {
    result_error(r, "out of memory");
    free(program_u); free(cwd_u);
    return 0;
  }
  wchar_t *program_w = wide_from_utf8(program_u, -1);
  wchar_t *cwd_w = wide_from_utf8(cwd_u, -1);
  char *cleanup_u = dup_bytes((const char *)cleanup_blob, Moonbit_array_length(cleanup_blob));
  wchar_t *cleanup_w = cleanup_u != NULL && cleanup_u[0] != '\0' ? wide_from_utf8(cleanup_u, -1) : NULL;
  int32_t arg_count = 0;
  wchar_t **args = wide_parts(args_blob, &arg_count);
  int32_t set_count = 0;
  wchar_t **set_entries = wide_parts(env_set_blob, &set_count);
  int32_t unset_count = 0;
  wchar_t **unset_names = wide_parts(env_unset_blob, &unset_count);

  free(program_u); free(cwd_u);
  if (program_w == NULL || cwd_w == NULL) {
    result_error(r, "invalid program or working directory");
    goto done;
  }
  wchar_t *app = resolve_program_w(program_w);
  if (app == NULL) {
    char *program_disp = utf8_from_wide(program_w);
    result_error(r, "runtime not found on PATH: %s", program_disp == NULL ? "(unknown)" : program_disp);
    free(program_disp);
    goto done;
  }

  WStr cmdline;
  w_init(&cmdline);
  w_append_quoted(&cmdline, app);
  for (int32_t i = 0; i < arg_count; i++) {
    w_append_c(&cmdline, L' ');
    w_append_quoted(&cmdline, args[i] == NULL ? L"" : args[i]);
  }

  wchar_t *env_block = build_env_block(set_entries, set_count, unset_names, unset_count);
  if (env_block == NULL) {
    result_error(r, "failed to build child environment");
    w_free(&cmdline);
    free(app);
    goto done;
  }

  HANDLE hIn = open_nul(GENERIC_READ);
  HANDLE hOut = INVALID_HANDLE_VALUE;
  HANDLE hErr = INVALID_HANDLE_VALUE;
  wchar_t *tmp_path = NULL;
  if (background) {
    hOut = open_nul(GENERIC_WRITE);
    hErr = hOut;
  } else if (!create_output_file(&tmp_path, &hOut)) {
    result_error(r, "failed to create temporary output file");
    if (hIn != INVALID_HANDLE_VALUE) CloseHandle(hIn);
    free(env_block);
    w_free(&cmdline);
    free(app);
    goto done;
  } else {
    hErr = hOut;
  }
  if (hIn == INVALID_HANDLE_VALUE || hOut == INVALID_HANDLE_VALUE) {
    result_error(r, "failed to open standard handles");
    if (hIn != INVALID_HANDLE_VALUE) CloseHandle(hIn);
    if (hOut != INVALID_HANDLE_VALUE) CloseHandle(hOut);
    if (tmp_path != NULL) { DeleteFileW(tmp_path); free(tmp_path); }
    free(env_block);
    w_free(&cmdline);
    free(app);
    goto done;
  }

  STARTUPINFOW si;
  memset(&si, 0, sizeof(si));
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESTDHANDLES;
  si.hStdInput = hIn;
  si.hStdOutput = hOut;
  si.hStdError = hErr;
  PROCESS_INFORMATION pi;
  memset(&pi, 0, sizeof(pi));

  DWORD flags = CREATE_UNICODE_ENVIRONMENT | CREATE_NO_WINDOW;
  if (background) flags |= CREATE_NEW_PROCESS_GROUP;
  else flags |= CREATE_SUSPENDED;

  HANDLE hJob = NULL;
  if (!background) {
    hJob = CreateJobObjectW(NULL, NULL);
    if (hJob != NULL) {
      JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli;
      memset(&jeli, 0, sizeof(jeli));
      jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
      if (!SetInformationJobObject(hJob, JobObjectExtendedLimitInformation, &jeli, sizeof(jeli))) {
        CloseHandle(hJob);
        hJob = NULL;
      }
    }
  }

  DWORD create_flags = flags;
  BOOL ok = CreateProcessW(app, cmdline.data, NULL, NULL, TRUE, create_flags,
                           env_block, cwd_w, &si, &pi);
  if (!ok) {
    DWORD err = GetLastError();
    if (hJob != NULL) CloseHandle(hJob);
    if (tmp_path != NULL) { CloseHandle(hOut); DeleteFileW(tmp_path); free(tmp_path); }
    else { if (hOut != INVALID_HANDLE_VALUE) CloseHandle(hOut); }
    if (hIn != INVALID_HANDLE_VALUE) CloseHandle(hIn);
    result_error(r, "failed to start process (win32 error %lu)", (unsigned long)err);
    free(env_block);
    w_free(&cmdline);
    free(app);
    goto done;
  }
  CloseHandle(hIn);
  if (background) {
    if (hOut != INVALID_HANDLE_VALUE) CloseHandle(hOut);
    r->status = CM_EXEC_STATUS_BACKGROUND;
    r->pid = (int32_t)pi.dwProcessId;
    if (cleanup_w != NULL) spawn_background_reaper(r->pid, cleanup_w);
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    free(env_block);
    w_free(&cmdline);
    free(app);
    goto done;
  }

  if (hJob != NULL) {
    if (!AssignProcessToJobObject(hJob, pi.hProcess)) {
      CloseHandle(hJob);
      hJob = NULL;
    }
  }
  ResumeThread(pi.hThread);
  CloseHandle(pi.hThread);

  DWORD wait = WaitForSingleObject(pi.hProcess, timeout_ms > 0 ? (DWORD)timeout_ms : 0);
  if (wait == WAIT_TIMEOUT) {
    r->status = CM_EXEC_STATUS_TIMEOUT;
    if (hJob != NULL) TerminateJobObject(hJob, 1);
    TerminateProcess(pi.hProcess, 1);
    WaitForSingleObject(pi.hProcess, 2000);
  } else if (wait == WAIT_FAILED) {
    result_error(r, "waiting for process failed (win32 error %lu)", (unsigned long)GetLastError());
  } else {
    r->status = CM_EXEC_STATUS_OK;
  }
  DWORD code = 0;
  if (GetExitCodeProcess(pi.hProcess, &code)) {
    r->exit_code = (int32_t)code;
  }
  if (hJob != NULL) CloseHandle(hJob);
  CloseHandle(pi.hProcess);

  if (r->status == CM_EXEC_STATUS_ERROR) {
    CloseHandle(hOut);
    DeleteFileW(tmp_path);
    free(tmp_path);
  } else {
    LARGE_INTEGER size;
    size.QuadPart = 0;
    GetFileSizeEx(hOut, &size);
    int64_t total = size.QuadPart;
    if (total > CM_EXEC_CAPTURE_CAP) {
      r->truncated = 1;
      total = CM_EXEC_CAPTURE_CAP;
    }
    if (total < 0) total = 0;
    char *raw = (char *)malloc((size_t)total + 1);
    if (raw == NULL) {
      result_error(r, "out of memory while reading output");
    } else {
      SetFilePointer(hOut, 0, NULL, FILE_BEGIN);
      DWORD got = 0;
      int32_t to_read = total > 0x7FFFFFFF ? 0x7FFFFFFF : (int32_t)total;
      if (to_read > 0) ReadFile(hOut, raw, (DWORD)to_read, &got, NULL);
      raw[got] = '\0';
      int32_t out_len = 0;
      char *normalized = normalize_output(raw, (int32_t)got, &out_len);
      free(raw);
      free(r->output);
      r->output = normalized == NULL ? (char *)calloc(1, 1) : normalized;
      r->output_len = normalized == NULL ? 0 : out_len;
    }
    CloseHandle(hOut);
    DeleteFileW(tmp_path);
    free(tmp_path);
  }
  free(env_block);
  w_free(&cmdline);
  free(app);

done:
  free_wide_parts(args, arg_count);
  free_wide_parts(set_entries, set_count);
  free_wide_parts(unset_names, unset_count);
  free(program_w);
  free(cwd_w);
  free(cleanup_u);
  if (cleanup_w != NULL) free(cleanup_w);
  return status;
}

#else /* POSIX */

static char **copy_c_parts(moonbit_bytes_t blob, int32_t *out_count) {
  return split_parts(blob, out_count);
}

static int accessible_executable(const char *path) {
  struct stat st;
  if (stat(path, &st) != 0) return 0;
  if (!S_ISREG(st.st_mode)) return 0;
  return access(path, X_OK) == 0;
}

static char *resolve_program(const char *name) {
  if (name == NULL || name[0] == '\0') return NULL;
  if (strchr(name, '/') != NULL) {
    char *copy = dup_bytes(name, (int32_t)strlen(name));
    return copy != NULL && accessible_executable(copy) ? copy : (free(copy), (char *)NULL);
  }
  const char *path = getenv("PATH");
  if (path == NULL) path = _PATH_DEFPATH;
  char *paths = dup_bytes(path, (int32_t)strlen(path));
  if (paths == NULL) return NULL;
  char *save = NULL;
  for (char *dir = strtok_r(paths, ":", &save); dir != NULL; dir = strtok_r(NULL, ":", &save)) {
    size_t need = strlen(dir) + strlen(name) + 2;
    char *candidate = (char *)malloc(need);
    if (candidate == NULL) continue;
    snprintf(candidate, need, "%s/%s", dir, name);
    if (accessible_executable(candidate)) {
      free(paths);
      return candidate;
    }
    free(candidate);
  }
  free(paths);
  return NULL;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_exec_which(moonbit_bytes_t program) {
  char *p = dup_bytes((const char *)program, Moonbit_array_length(program));
  if (p == NULL) return moonbit_make_bytes(0, 0);
  char *resolved = resolve_program(p);
  free(p);
  if (resolved == NULL) return moonbit_make_bytes(0, 0);
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)strlen(resolved), 0);
  if (out != NULL) memcpy(out, resolved, strlen(resolved));
  free(resolved);
  return out;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_exec_os(void) {
  const char *name = "linux";
#if defined(__APPLE__)
  name = "darwin";
#endif
  int32_t len = (int32_t)strlen(name);
  moonbit_bytes_t out = moonbit_make_bytes(len, 0);
  if (out != NULL) memcpy(out, name, (size_t)len);
  return out;
}

MOONBIT_FFI_EXPORT int32_t cm_exec_path_exists(moonbit_bytes_t path) {
  char *p = dup_bytes((const char *)path, Moonbit_array_length(path));
  if (p == NULL) return 0;
  struct stat st;
  int ok = stat(p, &st) == 0 ? 1 : 0;
  free(p);
  return ok;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_exec_git_bash(void) {
  return moonbit_make_bytes(0, 0);
}

static int create_temp_script(const char *ext, const char *prefix, char **out_path, int *out_fd) {
  const char *tmp = getenv("TMPDIR");
  if (tmp == NULL || tmp[0] == '\0') tmp = "/tmp";
  static int counter = 0;
  for (int attempt = 0; attempt < 64; attempt++) {
    int c = ++counter;
    size_t need = strlen(tmp) + strlen(prefix) + strlen(ext) + 80;
    char *path = (char *)malloc(need);
    if (path == NULL) return 0;
    snprintf(path, need, "%s/%s%ld-%ld-%d%s", tmp, prefix, (long)getpid(), (long)time(NULL), c, ext);
    int fd = open(path, O_CREAT | O_EXCL | O_WRONLY, 0600);
    if (fd >= 0) {
      *out_path = path;
      *out_fd = fd;
      return 1;
    }
    free(path);
  }
  return 0;
}

static int32_t posix_run(moonbit_bytes_t program_blob, moonbit_bytes_t args_blob,
                         moonbit_bytes_t cwd_blob, moonbit_bytes_t env_set_blob,
                         moonbit_bytes_t env_unset_blob, int32_t timeout_ms,
                         int32_t background, moonbit_bytes_t cleanup_blob,
                         CmExecResult *r) {
  int32_t status = 0;
  char *program = dup_bytes((const char *)program_blob, Moonbit_array_length(program_blob));
  char *cwd = dup_bytes((const char *)cwd_blob, Moonbit_array_length(cwd_blob));
  char *cleanup = dup_bytes((const char *)cleanup_blob, Moonbit_array_length(cleanup_blob));
  int32_t arg_count = 0;
  char **args = split_parts(args_blob, &arg_count);
  int32_t set_count = 0;
  char **set_entries = split_parts(env_set_blob, &set_count);
  int32_t unset_count = 0;
  char **unset_names = split_parts(env_unset_blob, &unset_count);
  char *runtime = NULL;
  if (program == NULL || cwd == NULL) {
    result_error(r, "out of memory");
    goto done;
  }
  runtime = resolve_program(program);
  if (runtime == NULL) {
    result_error(r, "runtime not found on PATH: %s", program);
    goto done;
  }

  char *tmp_path = NULL;
  int out_fd = -1;
  if (!background) {
    if (!create_temp_script(".txt", "cm-exec-", &tmp_path, &out_fd)) {
      result_error(r, "failed to create temporary output file");
      goto done;
    }
  }
  char *null_path = "/dev/null";
  int null_in = open(null_path, O_RDONLY);
  int null_out = background ? open(null_path, O_WRONLY) : out_fd;
  if (null_in < 0 || null_out < 0) {
    result_error(r, "failed to open standard handles");
    if (null_in >= 0) close(null_in);
    if (out_fd >= 0) close(out_fd);
    if (tmp_path != NULL) { unlink(tmp_path); free(tmp_path); }
    goto done;
  }

  char **argv = (char **)calloc((size_t)arg_count + 2, sizeof(char *));
  if (argv == NULL) {
    result_error(r, "out of memory");
    close(null_in);
    if (!background) { close(out_fd); unlink(tmp_path); free(tmp_path); }
    goto done;
  }
  argv[0] = runtime;
  for (int32_t i = 0; i < arg_count; i++) argv[i + 1] = args[i];

  pid_t pid = fork();
  if (pid < 0) {
    result_error(r, "failed to fork: %s", strerror(errno));
    free(argv);
    close(null_in);
    if (!background) { close(out_fd); unlink(tmp_path); free(tmp_path); }
    goto done;
  }
  if (pid == 0) {
    setpgid(0, 0);
    dup2(null_in, STDIN_FILENO);
    dup2(null_out, STDOUT_FILENO);
    dup2(null_out, STDERR_FILENO);
    if (null_in > 2) close(null_in);
    if (null_out > 2) close(null_out);
    for (int32_t i = 0; i < unset_count; i++) unsetenv(unset_names[i]);
    for (int32_t i = 0; i < set_count; i++) {
      char *eq = strchr(set_entries[i], '=');
      if (eq == NULL) continue;
      *eq = '\0';
      setenv(set_entries[i], eq + 1, 1);
    }
    if (chdir(cwd) != 0) _exit(126);
    execvp(runtime, argv);
    _exit(127);
  }

  close(null_in);
  if (!background) close(out_fd);
  else close(null_out);
  if (background) {
    r->status = CM_EXEC_STATUS_BACKGROUND;
    r->pid = (int32_t)pid;
  } else {
    int status_int = 0;
    int timed_out = 0;
    struct timespec start;
    clock_gettime(CLOCK_MONOTONIC, &start);
    for (;;) {
      pid_t w = waitpid(pid, &status_int, WNOHANG);
      if (w == pid) break;
      if (w < 0 && errno != EINTR) break;
      struct timespec now;
      clock_gettime(CLOCK_MONOTONIC, &now);
      long elapsed = (now.tv_sec - start.tv_sec) * 1000L + (now.tv_nsec - start.tv_nsec) / 1000000L;
      if (timeout_ms > 0 && elapsed >= timeout_ms) {
        timed_out = 1;
        kill(-pid, SIGKILL);
        kill(pid, SIGKILL);
        waitpid(pid, &status_int, 0);
        break;
      }
      struct timespec pause = { 0, 10000000L };
      nanosleep(&pause, NULL);
    }
    if (timed_out) {
      r->status = CM_EXEC_STATUS_TIMEOUT;
    } else {
      r->status = CM_EXEC_STATUS_OK;
      if (WIFEXITED(status_int)) r->exit_code = WEXITSTATUS(status_int);
      else if (WIFSIGNALED(status_int)) r->exit_code = -WTERMSIG(status_int);
    }
    int fd = open(tmp_path, O_RDONLY);
    if (fd >= 0) {
      off_t size = lseek(fd, 0, SEEK_END);
      if (size < 0) size = 0;
      if ((int64_t)size > CM_EXEC_CAPTURE_CAP) {
        r->truncated = 1;
        size = (off_t)CM_EXEC_CAPTURE_CAP;
      }
      lseek(fd, 0, SEEK_SET);
      char *raw = (char *)malloc((size_t)size + 1);
      if (raw != NULL) {
        ssize_t got = read(fd, raw, (size_t)size);
        if (got < 0) got = 0;
        raw[got] = '\0';
        int32_t out_len = 0;
        char *normalized = normalize_output(raw, (int32_t)got, &out_len);
        free(raw);
        free(r->output);
        r->output = normalized == NULL ? (char *)calloc(1, 1) : normalized;
        r->output_len = normalized == NULL ? 0 : out_len;
      }
      close(fd);
    }
    unlink(tmp_path);
    free(tmp_path);
  }
  free(argv);
done:
  free(runtime);
  free(program);
  free(cwd);
  free(cleanup);
  free_parts(args, arg_count);
  free_parts(set_entries, set_count);
  free_parts(unset_names, unset_count);
  return status;
}

#endif

MOONBIT_FFI_EXPORT int64_t cm_exec_run(moonbit_bytes_t program, moonbit_bytes_t args_blob,
                                        moonbit_bytes_t cwd, moonbit_bytes_t env_set_blob,
                                        moonbit_bytes_t env_unset_blob, int32_t timeout_ms,
                                        int32_t background, moonbit_bytes_t cleanup_path) {
  CmExecResult *r = result_new();
  if (r == NULL) return 0;
#ifdef _WIN32
  windows_run(program, args_blob, cwd, env_set_blob, env_unset_blob, timeout_ms,
              background, cleanup_path, r);
#else
  posix_run(program, args_blob, cwd, env_set_blob, env_unset_blob, timeout_ms,
            background, cleanup_path, r);
#endif
  return (int64_t)(intptr_t)r;
}

MOONBIT_FFI_EXPORT int32_t cm_exec_status(int64_t handle) {
  CmExecResult *r = (CmExecResult *)(intptr_t)handle;
  return r == NULL ? CM_EXEC_STATUS_ERROR : r->status;
}

MOONBIT_FFI_EXPORT int32_t cm_exec_exit(int64_t handle) {
  CmExecResult *r = (CmExecResult *)(intptr_t)handle;
  return r == NULL ? 0 : r->exit_code;
}

MOONBIT_FFI_EXPORT int32_t cm_exec_pid(int64_t handle) {
  CmExecResult *r = (CmExecResult *)(intptr_t)handle;
  return r == NULL ? 0 : r->pid;
}

MOONBIT_FFI_EXPORT int32_t cm_exec_truncated(int64_t handle) {
  CmExecResult *r = (CmExecResult *)(intptr_t)handle;
  return r == NULL ? 0 : r->truncated;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_exec_output(int64_t handle) {
  CmExecResult *r = (CmExecResult *)(intptr_t)handle;
  if (r == NULL || r->output_len <= 0) return moonbit_make_bytes(0, 0);
  moonbit_bytes_t out = moonbit_make_bytes(r->output_len, 0);
  if (out != NULL) memcpy(out, r->output, (size_t)r->output_len);
  return out;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_exec_error(int64_t handle) {
  CmExecResult *r = (CmExecResult *)(intptr_t)handle;
  if (r == NULL || r->error == NULL) return moonbit_make_bytes(0, 0);
  int32_t len = (int32_t)strlen(r->error);
  moonbit_bytes_t out = moonbit_make_bytes(len, 0);
  if (out != NULL) memcpy(out, r->error, (size_t)len);
  return out;
}

MOONBIT_FFI_EXPORT void cm_exec_free(int64_t handle) {
  CmExecResult *r = (CmExecResult *)(intptr_t)handle;
  if (r == NULL) return;
  free(r->output);
  free(r->error);
  free(r);
}

/* Write a temporary script file and return its path (UTF-8). `ext` is without
 * the leading dot. PowerShell scripts get a UTF-8 BOM so Windows PowerShell
 * 5.1 decodes non-ASCII source correctly. Returns empty on failure. */
MOONBIT_FFI_EXPORT moonbit_bytes_t cm_exec_write_temp(moonbit_bytes_t ext_blob, moonbit_bytes_t content_blob) {
  char *ext = dup_bytes((const char *)ext_blob, Moonbit_array_length(ext_blob));
  if (ext == NULL) return moonbit_make_bytes(0, 0);
  for (char *p = ext; *p; p++) {
    if (!((*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z') ||
          (*p >= '0' && *p <= '9'))) {
      *p = '\0';
      break;
    }
  }
  int32_t content_len = Moonbit_array_length(content_blob);
#ifdef _WIN32
  wchar_t ext_w[32];
  ext_w[0] = L'.';
  MultiByteToWideChar(CP_UTF8, 0, ext, -1, ext_w + 1, 30);
  wchar_t tmpdir[MAX_PATH + 2];
  DWORD n = GetTempPathW(MAX_PATH + 1, tmpdir);
  if (n == 0) { free(ext); return moonbit_make_bytes(0, 0); }
  static volatile LONG counter = 0;
  wchar_t *path = (wchar_t *)malloc((wcslen(tmpdir) + 96) * sizeof(wchar_t));
  if (path == NULL) { free(ext); return moonbit_make_bytes(0, 0); }
  HANDLE h = INVALID_HANDLE_VALUE;
  for (int attempt = 0; attempt < 64; attempt++) {
    LONG c = InterlockedIncrement(&counter);
    size_t need = wcslen(tmpdir) + 96;
    _snwprintf(path, need, L"%scm-exec-%lu-%llu-%ld%s%s", tmpdir,
               (unsigned long)GetCurrentProcessId(), (unsigned long long)GetTickCount64(),
               (long)c, ext[0] != '\0' ? L"." : L"", ext[0] != '\0' ? ext_w + 1 : L"");
    h = CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_NEW,
                    FILE_ATTRIBUTE_TEMPORARY, NULL);
    if (h != INVALID_HANDLE_VALUE) break;
  }
  if (h == INVALID_HANDLE_VALUE) { free(path); free(ext); return moonbit_make_bytes(0, 0); }
  DWORD written = 0;
  if (strcmp(ext, "ps1") == 0) {
    const unsigned char bom[3] = { 0xEF, 0xBB, 0xBF };
    WriteFile(h, bom, 3, &written, NULL);
  }
  WriteFile(h, content_blob, (DWORD)content_len, &written, NULL);
  CloseHandle(h);
  char *u = utf8_from_wide(path);
  free(path);
  free(ext);
  if (u == NULL) return moonbit_make_bytes(0, 0);
  moonbit_bytes_t out = bytes_from_c(u, (int32_t)strlen(u));
  free(u);
  return out;
#else
  char ext_dot[40];
  if (ext[0] != '\0') snprintf(ext_dot, sizeof(ext_dot), ".%s", ext);
  else ext_dot[0] = '\0';
  char *path = NULL;
  int fd = -1;
  if (!create_temp_script(ext_dot, "cm-exec-", &path, &fd)) {
    free(ext);
    return moonbit_make_bytes(0, 0);
  }
  write(fd, content_blob, (size_t)content_len);
  close(fd);
  int32_t len = (int32_t)strlen(path);
  moonbit_bytes_t out = moonbit_make_bytes(len, 0);
  if (out != NULL) memcpy(out, path, (size_t)len);
  free(path);
  free(ext);
  return out;
#endif
}

MOONBIT_FFI_EXPORT void cm_exec_remove(moonbit_bytes_t path_blob) {
  char *p = dup_bytes((const char *)path_blob, Moonbit_array_length(path_blob));
  if (p == NULL) return;
#ifdef _WIN32
  wchar_t *w = wide_from_utf8(p, -1);
  if (w != NULL) { DeleteFileW(w); free(w); }
#else
  unlink(p);
#endif
  free(p);
}

/* Wait for a background process id and then remove its temporary script. Used
 * by the hidden __exec-reaper command, so cleanup does not depend on the
 * process that answered the tool call staying alive. */
MOONBIT_FFI_EXPORT void cm_exec_reap(int32_t pid, moonbit_bytes_t path_blob) {
#ifdef _WIN32
  char *p = dup_bytes((const char *)path_blob, Moonbit_array_length(path_blob));
  if (p == NULL) return;
  wchar_t *w = wide_from_utf8(p, -1);
  free(p);
  if (w == NULL) return;
  HANDLE h = OpenProcess(SYNCHRONIZE, FALSE, (DWORD)pid);
  if (h != NULL) {
    WaitForSingleObject(h, INFINITE);
    CloseHandle(h);
  }
  DeleteFileW(w);
  free(w);
#else
  char *p = dup_bytes((const char *)path_blob, Moonbit_array_length(path_blob));
  if (p == NULL) return;
  while (pid > 0 && kill((pid_t)pid, 0) == 0) {
    struct timespec pause = { 0, 50000000L };
    nanosleep(&pause, NULL);
  }
  unlink(p);
  free(p);
#endif
}
