// Host file descriptors for the native CLI. All filesystem parsing stays in MoonBit.
#ifndef _WIN32
#define _FILE_OFFSET_BITS 64
#define _POSIX_C_SOURCE 200809L
#endif
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/stat.h>
#include "moonbit.h"

#ifdef _WIN32
#include <io.h>
#include <wchar.h>
typedef moonbit_string_t moonfs_path;
#define fs_read _read
#define fs_write _write
#define fs_close _close
#else
#include <unistd.h>
typedef moonbit_bytes_t moonfs_path;
#define fs_read read
#define fs_write write
#define fs_close close
#endif

// output == 1 always creates a new file, including when path is a dangling link.
MOONBIT_FFI_EXPORT int32_t moonfs_open_fd(moonfs_path path, int32_t output) {
#ifdef _WIN32
  int flags = _O_BINARY | _O_NOINHERIT |
              (output ? _O_WRONLY | _O_CREAT | _O_EXCL : _O_RDONLY);
  int fd = _wopen((const wchar_t *)path, flags, _S_IREAD | _S_IWRITE);
#else
  int flags = O_CLOEXEC | (output ? O_WRONLY | O_CREAT | O_EXCL : O_RDONLY);
  int fd = open((const char *)path, flags, 0600);
#endif
  return fd < 0 && errno == EEXIST ? -2 : fd;
}

MOONBIT_FFI_EXPORT int64_t moonfs_file_size(int32_t fd) {
#ifdef _WIN32
  struct _stati64 s;
  if (_fstati64(fd, &s) != 0 || (s.st_mode & _S_IFMT) != _S_IFREG)
    return -1;
#else
  struct stat s;
  if (fstat(fd, &s) != 0 || !S_ISREG(s.st_mode))
    return -1;
#endif
  return s.st_size;
}

// Each handle belongs to one synchronous CLI invocation. Never truncate offsets
// to long (which is 32 bits even on 64-bit Windows).
MOONBIT_FFI_EXPORT int32_t moonfs_read_exact(int32_t fd, int64_t offset,
                                            moonbit_bytes_t data, int32_t count) {
#ifdef _WIN32
  if (_lseeki64(fd, offset, SEEK_SET) < 0)
    return -1;
#else
  if (lseek(fd, offset, SEEK_SET) < 0)
    return -1;
#endif
  for (int32_t done = 0; done < count;) {
    int32_t n = (int32_t)fs_read(fd, data + done, count - done);
    if (n < 0 && errno == EINTR)
      continue;
    if (n <= 0)
      return -1;
    done += n;
  }
  return 0;
}

MOONBIT_FFI_EXPORT int32_t moonfs_write_all(int32_t fd, moonbit_bytes_t data,
                                           int32_t count) {
  for (int32_t done = 0; done < count;) {
    int32_t n = (int32_t)fs_write(fd, data + done, count - done);
    if (n < 0 && errno == EINTR)
      continue;
    if (n <= 0)
      return -1;
    done += n;
  }
  return 0;
}

MOONBIT_FFI_EXPORT int32_t moonfs_close_fd(int32_t fd) { return fs_close(fd); }
