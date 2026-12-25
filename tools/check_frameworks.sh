#!/bin/sh
# Fails if an iPhone app contains a code library that Integrity.swift does not
# expect, or lacks one it lists. Usage: check_frameworks.sh Runner.app
set -eu
here=$(dirname "$0")
want=$(sed -n 's/.*ownFrameworks: Set<String> = \[\(.*\)\].*/\1/p' "$here/../app/ios/Runner/Integrity.swift" | tr -d '" ' | tr ',' '\n' | sort)
have=$(find "$1/Frameworks" -maxdepth 1 -mindepth 1 | sed 's|.*/||; s|\.framework$||' | sort)
if [ "$want" != "$have" ]; then
  printf '::error::Integrity.swift lists:\n%s\nThe app contains:\n%s\n' "$want" "$have"
  exit 1
fi
