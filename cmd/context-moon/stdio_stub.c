#include <moonbit.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#ifdef _WIN32
#include <io.h>
#include <windows.h>
#else
#include <dirent.h>
#include <unistd.h>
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
MOONBIT_FFI_EXPORT int32_t cm_cli_file_exists(moonbit_bytes_t path) {
#ifdef _WIN32
  int32_t n = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)n + 1);
  if (p == NULL) return 0;
  if (n > 0) memcpy(p, path, (size_t)n);
  p[n] = '\0';
  int wl = MultiByteToWideChar(CP_UTF8, 0, p, -1, NULL, 0);
  wchar_t *wp = (wchar_t *)malloc((size_t)wl * sizeof(wchar_t));
  int ok = 0;
  if (wp != NULL && wl > 0) {
    MultiByteToWideChar(CP_UTF8, 0, p, -1, wp, wl);
    DWORD attrs = GetFileAttributesW(wp);
    ok = (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0) ? 1 : 0;
  }
  free(wp); free(p);
  return ok;
#else
  FILE *f = fopen((const char *)path, "rb");
  if (f == NULL) return 0;
  fclose(f);
  return 1;
#endif
}

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_cli_read_file(moonbit_bytes_t path) {
#ifdef _WIN32
  int32_t n = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)n + 1);
  if (p == NULL) return moonbit_make_bytes(0, 0);
  if (n > 0) memcpy(p, path, (size_t)n);
  p[n] = '\0';
  int wl = MultiByteToWideChar(CP_UTF8, 0, p, -1, NULL, 0);
  if (wl <= 0) { free(p); return moonbit_make_bytes(0, 0); }
  wchar_t *wp = (wchar_t *)malloc((size_t)wl * sizeof(wchar_t));
  if (wp == NULL) { free(p); return moonbit_make_bytes(0, 0); }
  MultiByteToWideChar(CP_UTF8, 0, p, -1, wp, wl);
  free(p);
  FILE *f = _wfopen(wp, L"rb");
  free(wp);
#else
  int32_t n = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)n + 1);
  if (p == NULL) return moonbit_make_bytes(0, 0);
  if (n > 0) memcpy(p, path, (size_t)n);
  p[n] = '\0';
  FILE *f = fopen(p, "rb");
  free(p);
#endif
  if (f == NULL) return moonbit_make_bytes(0, 0);
  if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return moonbit_make_bytes(0, 0); }
  long size = ftell(f);
  if (size <= 0 || size > 16 * 1024 * 1024 || fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)size, 0);
  size_t got = fread(out, 1, (size_t)size, f);
  fclose(f);
  if (got != (size_t)size) return moonbit_make_bytes(0, 0);
  return out;
}

MOONBIT_FFI_EXPORT int32_t cm_cli_write_file(moonbit_bytes_t path, moonbit_bytes_t data) {
  FILE *f = NULL;
#ifdef _WIN32
  int32_t n = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)n + 1);
  if (p == NULL) return 0;
  if (n > 0) memcpy(p, path, (size_t)n);
  p[n] = '\0';
  int wl = MultiByteToWideChar(CP_UTF8, 0, p, -1, NULL, 0);
  if (wl <= 0) { free(p); return 0; }
  wchar_t *wp = (wchar_t *)malloc((size_t)wl * sizeof(wchar_t));
  if (wp == NULL) { free(p); return 0; }
  MultiByteToWideChar(CP_UTF8, 0, p, -1, wp, wl);
  free(p);
  f = _wfopen(wp, L"wb");
  free(wp);
#else
  int32_t n = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)n + 1);
  if (p == NULL) return 0;
  if (n > 0) memcpy(p, path, (size_t)n);
  p[n] = '\0';
  f = fopen(p, "wb");
  free(p);
#endif
  if (f == NULL) return 0;
  int32_t len = Moonbit_array_length(data);
  size_t got = len > 0 ? fwrite(data, 1, (size_t)len, f) : 0;
  int ok = fclose(f) == 0 && got == (size_t)len;
  return ok ? 1 : 0;
}

MOONBIT_FFI_EXPORT int32_t cm_cli_delete_file(moonbit_bytes_t path) {
#ifdef _WIN32
  int32_t n = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)n + 1);
  if (p == NULL) return 0;
  if (n > 0) memcpy(p, path, (size_t)n);
  p[n] = '\0';
  int wl = MultiByteToWideChar(CP_UTF8, 0, p, -1, NULL, 0);
  if (wl <= 0) { free(p); return 0; }
  wchar_t *wp = (wchar_t *)malloc((size_t)wl * sizeof(wchar_t));
  if (wp == NULL) { free(p); return 0; }
  MultiByteToWideChar(CP_UTF8, 0, p, -1, wp, wl);
  free(p);
  int ok = _wremove(wp) == 0;
  free(wp);
  return ok ? 1 : 0;
#else
  int32_t n = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)n + 1);
  if (p == NULL) return 0;
  if (n > 0) memcpy(p, path, (size_t)n);
  p[n] = '\0';
  int ok = remove(p) == 0;
  free(p);
  return ok ? 1 : 0;
#endif
}

#ifndef _WIN32
static void cm_cli_buf_append(char **buf, size_t *len, size_t *cap, const char *s) {
  size_t n = strlen(s);
  if (*len + n + 2 > *cap) {
    size_t next = *cap == 0 ? 256 : *cap;
    while (next < *len + n + 2) next *= 2;
    char *nb = (char *)realloc(*buf, next);
    if (nb == NULL) return;
    *buf = nb;
    *cap = next;
  }
  memcpy(*buf + *len, s, n);
  *len += n;
  (*buf)[(*len)++] = '\n';
}
#endif

MOONBIT_FFI_EXPORT moonbit_bytes_t cm_cli_list_dir(moonbit_bytes_t path) {
  char *buf = NULL;
  size_t len = 0;
  size_t cap = 0;
#ifdef _WIN32
  int32_t n = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)n + 1);
  if (p == NULL) return moonbit_make_bytes(0, 0);
  if (n > 0) memcpy(p, path, (size_t)n);
  p[n] = '\0';
  int wl = MultiByteToWideChar(CP_UTF8, 0, p, -1, NULL, 0);
  if (wl <= 0) { free(p); return moonbit_make_bytes(0, 0); }
  wchar_t *wp = (wchar_t *)malloc((size_t)wl * sizeof(wchar_t));
  if (wp == NULL) { free(p); return moonbit_make_bytes(0, 0); }
  MultiByteToWideChar(CP_UTF8, 0, p, -1, wp, wl);
  free(p);
  size_t wlen = wcslen(wp);
  wchar_t *pat = (wchar_t *)malloc((wlen + 3) * sizeof(wchar_t));
  if (pat == NULL) { free(wp); return moonbit_make_bytes(0, 0); }
  wcscpy(pat, wp);
  wcscat(pat, L"\\*");
  free(wp);
  WIN32_FIND_DATAW fd;
  HANDLE h = FindFirstFileW(pat, &fd);
  free(pat);
  if (h == INVALID_HANDLE_VALUE) return moonbit_make_bytes(0, 0);
  do {
    if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
    int bytes = WideCharToMultiByte(CP_UTF8, 0, fd.cFileName, -1, NULL, 0, NULL, NULL);
    if (bytes <= 1) continue;
    char *name = (char *)malloc((size_t)bytes);
    if (name == NULL) continue;
    WideCharToMultiByte(CP_UTF8, 0, fd.cFileName, -1, name, bytes, NULL, NULL);
    size_t need = len + (size_t)bytes;
    if (need > cap) {
      size_t next = cap == 0 ? 256 : cap;
      while (next < need) next *= 2;
      char *nb = (char *)realloc(buf, next);
      if (nb == NULL) { free(name); continue; }
      buf = nb;
      cap = next;
    }
    memcpy(buf + len, name, (size_t)bytes - 1);
    len += (size_t)bytes - 1;
    buf[len++] = '\n';
    free(name);
  } while (FindNextFileW(h, &fd));
  FindClose(h);
#else
  int32_t n = Moonbit_array_length(path);
  char *p = (char *)malloc((size_t)n + 1);
  if (p == NULL) return moonbit_make_bytes(0, 0);
  if (n > 0) memcpy(p, path, (size_t)n);
  p[n] = '\0';
  DIR *d = opendir(p);
  free(p);
  if (d == NULL) return moonbit_make_bytes(0, 0);
  struct dirent *e;
  while ((e = readdir(d)) != NULL) {
    if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
    cm_cli_buf_append(&buf, &len, &cap, e->d_name);
  }
  closedir(d);
#endif
  if (buf == NULL) return moonbit_make_bytes(0, 0);
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)len, 0);
  if (len > 0) memcpy(out, buf, len);
  free(buf);
  return out;
}
