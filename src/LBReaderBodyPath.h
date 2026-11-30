#pragma once
#include <string.h>

// Both paths are already canonical. A sibling with the same name prefix is not inside root.
static inline int LBReaderBodyInsideRoot(const char *root, const char *file) {
  if (!root || !file || root[0] != '/' || file[0] != '/') return 0;
  size_t n = strlen(root);
  if (n == 1) return file[1] != '\0';
  return strncmp(root, file, n) == 0 && file[n] == '/' && file[n + 1] != '\0';
}
