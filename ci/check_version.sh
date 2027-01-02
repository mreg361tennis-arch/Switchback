#!/bin/bash
# The version inside a built app (and its widget) must be the one in ios/project.yml; it showed 1.0 until 0.7.7.
# Usage: ci/check_version.sh path/to/Switchback.app   (macOS: needs plutil)
set -uo pipefail
app="$1"; here=$(cd "$(dirname "$0")/.." && pwd); fail=0
want_v=$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([^"]*\)"\{0,1\}.*/\1/p' "$here/ios/project.yml" | head -1)
want_b=$(sed -n 's/^ *CURRENT_PROJECT_VERSION: *"\{0,1\}\([^"]*\)"\{0,1\}.*/\1/p' "$here/ios/project.yml" | head -1)
for b in "$app" "$app"/PlugIns/*.appex; do
  [ -f "$b/Info.plist" ] || continue
  v=$(plutil -extract CFBundleShortVersionString raw -o - "$b/Info.plist" 2>/dev/null || true)
  n=$(plutil -extract CFBundleVersion raw -o - "$b/Info.plist" 2>/dev/null || true)
  if [ "$v" = "$want_v" ] && [ "$n" = "$want_b" ]; then echo "  version $(basename "$b"): $v ($n), as in project.yml"
  else echo "FAIL: $(basename "$b") says version $v ($n), ios/project.yml says $want_v ($want_b)"; fail=1; fi
done
exit $fail
