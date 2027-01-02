#!/usr/bin/env bash
# Prints the section of CHANGELOG.md for a version (1.2.3, without the v). Prints nothing if there is none.
set -euo pipefail
awk -v version="${1:?usage: release_notes.sh VERSION}" '
  /^## / { found = ($2 == version); if (found) print "## What'"'"'s new\n"; started = 0; next }
  found && (started || NF) { started = 1; print }
' "$(dirname "$0")/../CHANGELOG.md"
