// Minimal native FFI for core/project: path canonicalization and small file helpers.
// Windows realpath uses GetFinalPathNameByHandleW (VOLUME_NAME_DOS) and strips the
// \\?\ prefix, matching Node fs.realpathSync.native (what upstream uses to hash
// the git common dir). POSIX uses realpath(3).

#if defined(_WIN32)
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <direct.h>
#include <wchar.h>
#else
#include <dirent.h>
#include <stdio.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#include <moonbit.h>
#include <stdint.h>

#define CM_MAX_SMALL_FILE ((int64_t)1024 * 1024)

static moonbit_bytes_t cm_empty_bytes(void) { return moonbit_make_bytes(0, 0); }

#if defined(_WIN32)

static char *cm_to_cstr(moonbit_bytes_t b) {
  int32_t n = Moonbit_array_length(b);
  char *s = (char *)malloc((size_t)n + 1);
  if (s == NULL) return NULL;
  if (n > 0) memcpy(s, b, (size_t)n);
  s[n] = '\0';
  return s;
}

static wchar_t *cm_utf8_to_wide(const char *s) {
  if (s == NULL) return NULL;
  int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, -1, NULL, 0);
  if (n <= 0) return NULL;
  wchar_t *w = (wchar_t *)malloc((size_t)n * sizeof(wchar_t));
  if (w == NULL) return NULL;
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, -1, w, n) <= 0) {
    free(w);
    return NULL;
  }
  return w;
}

static moonbit_bytes_t cm_wide_to_bytes(const wchar_t *w) {
  int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, NULL, 0, NULL, NULL);
  if (n <= 0) return cm_empty_bytes();
  char *tmp = (char *)malloc((size_t)n);
  if (tmp == NULL) return cm_empty_bytes();
  if (WideCharToMultiByte(CP_UTF8, 0, w, -1, tmp, n, NULL, NULL) <= 0) {
    free(tmp);
    return cm_empty_bytes();
  }
  moonbit_bytes_t out = moonbit_make_bytes(n - 1, 0);
  if (n > 1) memcpy(out, tmp, (size_t)(n - 1));
  free(tmp);
  return out;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_project_realpath(moonbit_bytes_t path) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return cm_empty_bytes();
  wchar_t *wp = cm_utf8_to_wide(p);
  free(p);
  if (wp == NULL) return cm_empty_bytes();
  // FILE_FLAG_BACKUP_SEMANTICS lets us open directories and reparse points.
  HANDLE h = CreateFileW(wp, 0,
                         FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                         NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  free(wp);
  if (h == INVALID_HANDLE_VALUE) return cm_empty_bytes();
  DWORD cap = 512;
  wchar_t *buf = NULL;
  for (;;) {
    wchar_t *nb = (wchar_t *)malloc((size_t)cap * sizeof(wchar_t));
    if (nb == NULL) {
      CloseHandle(h);
      return cm_empty_bytes();
    }
    DWORD n = GetFinalPathNameByHandleW(h, nb, cap, FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    if (n == 0) {
      free(nb);
      CloseHandle(h);
      return cm_empty_bytes();
    }
    if (n < cap) {
      buf = nb;
      break;
    }
    free(nb);
    cap = n + 1;
  }
  CloseHandle(h);
  wchar_t *alloc = buf;
  wchar_t *final = buf;
  if (wcsncmp(final, L"\\\\?\\UNC\\", 8) == 0) {
    size_t rest = wcslen(final + 8);
    wchar_t *tmp = (wchar_t *)malloc((rest + 3) * sizeof(wchar_t));
    if (tmp == NULL) {
      free(buf);
      return cm_empty_bytes();
    }
    tmp[0] = L'\\';
    tmp[1] = L'\\';
    memcpy(tmp + 2, final + 8, (rest + 1) * sizeof(wchar_t));
    free(buf);
    alloc = tmp;
    final = tmp;
  } else if (wcsncmp(final, L"\\\\?\\", 4) == 0) {
    final = final + 4;
  }
  moonbit_bytes_t out = cm_wide_to_bytes(final);
  free(alloc);
  return out;
}

MOONBIT_FFI_EXPORT
int32_t cm_project_path_kind(moonbit_bytes_t path) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return 0;
  wchar_t *wp = cm_utf8_to_wide(p);
  free(p);
  if (wp == NULL) return 0;
  // Open with FILE_FLAG_BACKUP_SEMANTICS (and without OPEN_REPARSE_POINT) so
  // symlinks and junctions are followed, matching Node statSync().
  HANDLE h = CreateFileW(wp, 0,
                         FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                         NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
  free(wp);
  if (h == INVALID_HANDLE_VALUE) return 0;
  BY_HANDLE_FILE_INFORMATION info;
  int32_t kind = 1;
  if (GetFileInformationByHandle(h, &info)) {
    kind = (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? 2 : 1;
  }
  CloseHandle(h);
  return kind;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_project_read_file(moonbit_bytes_t path) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return cm_empty_bytes();
  wchar_t *wp = cm_utf8_to_wide(p);
  free(p);
  if (wp == NULL) return cm_empty_bytes();
  HANDLE h = CreateFileW(wp, GENERIC_READ,
                         FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                         NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
  free(wp);
  if (h == INVALID_HANDLE_VALUE) return cm_empty_bytes();
  LARGE_INTEGER size;
  if (!GetFileSizeEx(h, &size) || size.QuadPart < 0 || size.QuadPart > CM_MAX_SMALL_FILE) {
    CloseHandle(h);
    return cm_empty_bytes();
  }
  DWORD len = (DWORD)size.QuadPart;
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)len, 0);
  DWORD got = 0;
  if (len > 0) {
    if (!ReadFile(h, (void *)out, len, &got, NULL) || got != len) {
      CloseHandle(h);
      return cm_empty_bytes();
    }
  }
  CloseHandle(h);
  return out;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_project_getcwd(void) {
  DWORD need = GetCurrentDirectoryW(0, NULL);
  if (need == 0) return cm_empty_bytes();
  wchar_t *buf = (wchar_t *)malloc((size_t)need * sizeof(wchar_t));
  if (buf == NULL) return cm_empty_bytes();
  DWORD got = GetCurrentDirectoryW(need, buf);
  if (got == 0 || got >= need) {
    free(buf);
    return cm_empty_bytes();
  }
  moonbit_bytes_t out = cm_wide_to_bytes(buf);
  free(buf);
  return out;
}

MOONBIT_FFI_EXPORT
int32_t cm_project_is_windows(void) { return 1; }

// ---- helpers used by tests (temp dirs, fake repos) ----

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_project_make_temp_dir(moonbit_bytes_t prefix) {
  char *pp = cm_to_cstr(prefix);
  if (pp == NULL) return cm_empty_bytes();
  wchar_t *wp = cm_utf8_to_wide(pp);
  free(pp);
  if (wp == NULL) return cm_empty_bytes();
  wchar_t tmp[2048];
  DWORD n = GetTempPathW(2048, tmp);
  if (n == 0 || n >= 2048) {
    free(wp);
    return cm_empty_bytes();
  }
  size_t cap = (size_t)n + wcslen(wp) + 16;
  wchar_t *buf = (wchar_t *)malloc(cap * sizeof(wchar_t));
  if (buf == NULL) {
    free(wp);
    return cm_empty_bytes();
  }
  wcscpy(buf, tmp);
  wcscat(buf, wp);
  wcscat(buf, L"XXXXXX");
  free(wp);
  if (_wmktemp_s(buf, cap) != 0 || _wmkdir(buf) != 0) {
    free(buf);
    return cm_empty_bytes();
  }
  moonbit_bytes_t out = cm_wide_to_bytes(buf);
  free(buf);
  return out;
}

MOONBIT_FFI_EXPORT
int32_t cm_project_mkdir(moonbit_bytes_t path) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return -1;
  wchar_t *wp = cm_utf8_to_wide(p);
  free(p);
  if (wp == NULL) return -1;
  int rc = _wmkdir(wp);
  free(wp);
  return (int32_t)rc;
}

MOONBIT_FFI_EXPORT
int32_t cm_project_write_file(moonbit_bytes_t path, moonbit_bytes_t content) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return -1;
  wchar_t *wp = cm_utf8_to_wide(p);
  free(p);
  if (wp == NULL) return -1;
  HANDLE h = CreateFileW(wp, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS,
                         FILE_ATTRIBUTE_NORMAL, NULL);
  free(wp);
  if (h == INVALID_HANDLE_VALUE) return -1;
  int32_t len = Moonbit_array_length(content);
  DWORD written = 0;
  int ok = 1;
  if (len > 0) ok = WriteFile(h, (const void *)content, (DWORD)len, &written, NULL)
               && written == (DWORD)len;
  CloseHandle(h);
  return ok ? 0 : -1;
}

static int cm_remove_tree_wide(const wchar_t *path) {
  DWORD attrs = GetFileAttributesW(path);
  if (attrs == INVALID_FILE_ATTRIBUTES) return 0;
  if (!(attrs & FILE_ATTRIBUTE_DIRECTORY)) return DeleteFileW(path) ? 0 : -1;
  if (attrs & FILE_ATTRIBUTE_REPARSE_POINT) return RemoveDirectoryW(path) ? 0 : -1;
  size_t len = wcslen(path);
  wchar_t *pat = (wchar_t *)malloc((len + 3) * sizeof(wchar_t));
  if (pat == NULL) return -1;
  wcscpy(pat, path);
  wcscat(pat, L"\\*");
  WIN32_FIND_DATAW fd;
  HANDLE fh = FindFirstFileW(pat, &fd);
  if (fh != INVALID_HANDLE_VALUE) {
    do {
      if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
      wchar_t *child = (wchar_t *)malloc((len + wcslen(fd.cFileName) + 2) * sizeof(wchar_t));
      if (child != NULL) {
        wcscpy(child, path);
        wcscat(child, L"\\");
        wcscat(child, fd.cFileName);
        cm_remove_tree_wide(child);
        free(child);
      }
    } while (FindNextFileW(fh, &fd));
    FindClose(fh);
  }
  free(pat);
  return RemoveDirectoryW(path) ? 0 : -1;
}

MOONBIT_FFI_EXPORT
int32_t cm_project_remove_tree(moonbit_bytes_t path) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return -1;
  wchar_t *wp = cm_utf8_to_wide(p);
  free(p);
  if (wp == NULL) return -1;
  int rc = cm_remove_tree_wide(wp);
  free(wp);
  return (int32_t)rc;
}

#else // POSIX

static char *cm_to_cstr(moonbit_bytes_t b) {
  int32_t n = Moonbit_array_length(b);
  char *s = (char *)malloc((size_t)n + 1);
  if (s == NULL) return NULL;
  if (n > 0) memcpy(s, b, (size_t)n);
  s[n] = '\0';
  return s;
}

static moonbit_bytes_t cm_from_cstr(const char *s) {
  if (s == NULL) return cm_empty_bytes();
  size_t n = strlen(s);
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)n, 0);
  if (n > 0) memcpy(out, s, n);
  return out;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_project_realpath(moonbit_bytes_t path) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return cm_empty_bytes();
  char *r = realpath(p, NULL);
  free(p);
  if (r == NULL) return cm_empty_bytes();
  moonbit_bytes_t out = cm_from_cstr(r);
  free(r);
  return out;
}

MOONBIT_FFI_EXPORT
int32_t cm_project_path_kind(moonbit_bytes_t path) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return 0;
  struct stat st;
  int rc = stat(p, &st);
  free(p);
  if (rc != 0) return 0;
  return S_ISDIR(st.st_mode) ? 2 : 1;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_project_read_file(moonbit_bytes_t path) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return cm_empty_bytes();
  FILE *f = fopen(p, "rb");
  free(p);
  if (f == NULL) return cm_empty_bytes();
  if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return cm_empty_bytes(); }
  long len = ftell(f);
  if (len < 0 || (int64_t)len > CM_MAX_SMALL_FILE || fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return cm_empty_bytes();
  }
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)len, 0);
  size_t got = len > 0 ? fread(out, 1, (size_t)len, f) : 0;
  fclose(f);
  if (got != (size_t)len) return cm_empty_bytes();
  return out;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_project_getcwd(void) {
  char *r = getcwd(NULL, 0);
  if (r == NULL) return cm_empty_bytes();
  moonbit_bytes_t out = cm_from_cstr(r);
  free(r);
  return out;
}

MOONBIT_FFI_EXPORT
int32_t cm_project_is_windows(void) { return 0; }

MOONBIT_FFI_EXPORT
moonbit_bytes_t cm_project_make_temp_dir(moonbit_bytes_t prefix) {
  char *pp = cm_to_cstr(prefix);
  if (pp == NULL) return cm_empty_bytes();
  const char *base = getenv("TMPDIR");
  if (base == NULL || base[0] == '\0') base = "/tmp";
  size_t cap = strlen(base) + strlen(pp) + 16;
  char *buf = (char *)malloc(cap);
  if (buf == NULL) { free(pp); return cm_empty_bytes(); }
  snprintf(buf, cap, "%s/%sXXXXXX", base, pp);
  free(pp);
  char *r = mkdtemp(buf);
  if (r == NULL) { free(buf); return cm_empty_bytes(); }
  moonbit_bytes_t out = cm_from_cstr(r);
  free(buf);
  return out;
}

MOONBIT_FFI_EXPORT
int32_t cm_project_mkdir(moonbit_bytes_t path) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return -1;
  int rc = mkdir(p, 0777);
  free(p);
  return (int32_t)rc;
}

MOONBIT_FFI_EXPORT
int32_t cm_project_write_file(moonbit_bytes_t path, moonbit_bytes_t content) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return -1;
  FILE *f = fopen(p, "wb");
  free(p);
  if (f == NULL) return -1;
  int32_t len = Moonbit_array_length(content);
  size_t wrote = len > 0 ? fwrite(content, 1, (size_t)len, f) : 0;
  int ok = (wrote == (size_t)len) && (fclose(f) == 0);
  return ok ? 0 : -1;
}

static int cm_remove_tree_c(const char *path) {
  struct stat st;
  if (lstat(path, &st) != 0) return 0;
  if (!S_ISDIR(st.st_mode)) return unlink(path) == 0 ? 0 : -1;
  DIR *d = opendir(path);
  if (d != NULL) {
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
      if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
      size_t len = strlen(path) + strlen(ent->d_name) + 2;
      char *child = (char *)malloc(len);
      if (child != NULL) {
        snprintf(child, len, "%s/%s", path, ent->d_name);
        cm_remove_tree_c(child);
        free(child);
      }
    }
    closedir(d);
  }
  return rmdir(path) == 0 ? 0 : -1;
}

MOONBIT_FFI_EXPORT
int32_t cm_project_remove_tree(moonbit_bytes_t path) {
  char *p = cm_to_cstr(path);
  if (p == NULL) return -1;
  int rc = cm_remove_tree_c(p);
  free(p);
  return (int32_t)rc;
}

#endif
