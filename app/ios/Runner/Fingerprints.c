#include "Fingerprints.h"

#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <string.h>

// The tool looks for the marker and writes after it. Volatile, so that the
// compiler cannot assume it stays empty.
__attribute__((used)) static const volatile char slots[1024] = "VIBEINSTANTCHAT-FINGERPRINTS:";

const char *vibeinstantchat_fingerprints(void) {
  static char copy[sizeof slots];
  for (size_t i = 0; i < sizeof slots; i++) copy[i] = slots[i];
  copy[sizeof copy - 1] = 0;
  return copy + strlen("VIBEINSTANTCHAT-FINGERPRINTS:");
}

static char foreign[256];

const char *vibeinstantchat_foreign_library(void) { return foreign; }

static void loaded(const struct mach_header *header, intptr_t slide) {
  (void)slide;
  Dl_info info;
  if (foreign[0] || !dladdr(header, &info) || !info.dli_fname) return;
  const char *path = info.dli_fname;
  if (strncmp(path, "/private/var/", 13) == 0) path += 8;
  if (strncmp(path, "/var/", 5) != 0 || strstr(path, "/Runner.app/")) return;
  const char *name = strrchr(path, '/') + 1;
  strlcpy(foreign, name, sizeof foreign);
}

// Runs before main. dyld reports what is already loaded, then each new one.
__attribute__((constructor)) static void watch(void) {
  _dyld_register_func_for_add_image(loaded);
}
