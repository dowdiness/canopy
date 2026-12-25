#include <moonbit.h>
#include <sys/stat.h>

// The permission bits of a file, or -1 when it cannot be examined.
MOONBIT_FFI_EXPORT int32_t loomark_permission_of(const char *path) {
  struct stat status;
  return stat(path, &status) == 0 ? (int32_t)(status.st_mode & 0777) : -1;
}
