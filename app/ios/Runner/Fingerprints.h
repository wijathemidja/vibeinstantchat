#include <stddef.h>

/// One "name=sha256;" for each library, filled in by tools/fingerprints.py
/// after the build and before signing. Empty in builds made any other way.
const char *vibeinstantchat_fingerprints(void);

/// A library loaded from outside the app at any time since the start, even if
/// it has hidden itself since. Empty if none.
const char *vibeinstantchat_foreign_library(void);
