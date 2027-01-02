#!/bin/bash
# Opens a finished IPA and checks what Feather needs to read it.
# Prints the values and fails if the layout is wrong or a value is missing.
# Usage: ci/check_ipa.sh Switchback.ipa [more.ipa ...]   (macOS: needs plutil)
set -euo pipefail
fail=0
for ipa in "$@"; do
  echo "== $ipa ($(stat -f %z "$ipa" 2>/dev/null || stat -c %s "$ipa") bytes)"
  tmp=$(mktemp -d)
  unzip -q "$ipa" -d "$tmp"
  apps=$(ls -d "$tmp"/Payload/*.app 2>/dev/null || true)
  if [ -z "$apps" ]; then echo "FAIL: no Payload/<name>.app at the top of the zip"; ls "$tmp"; fail=1; continue; fi
  app=$(echo "$apps" | head -1)
  plist="$app/Info.plist"
  [ -f "$plist" ] || { echo "FAIL: $(basename "$app") has no Info.plist (the app did not finish building)"; fail=1; continue; }
  for k in CFBundleIdentifier CFBundleName CFBundleDisplayName CFBundleShortVersionString CFBundleVersion CFBundleExecutable; do
    v=$(plutil -extract "$k" raw -o - "$plist" 2>/dev/null || true)
    printf '  %-28s %s\n' "$k" "${v:-MISSING}"
    [ -n "$v" ] || fail=1
  done
  bash "$(dirname "$0")/check_version.sh" "$app" || fail=1
  exe=$(plutil -extract CFBundleExecutable raw -o - "$plist" 2>/dev/null || true)
  if [ -n "$exe" ] && [ -s "$app/$exe" ]; then echo "  program                      $(file -b "$app/$exe" | cut -c1-60)"
  else echo "  program                      MISSING"; fail=1; fi
  # Protected Planet boundaries belong only in Sharon's own Codemagic build, never in a public file
  if [ -n "$exe" ] && grep -q -a "data-gis.unep-wcmc.org" "$app/$exe"; then
    echo "  Protected Planet             in this build"
    [ "${SWITCHBACK_EXTRA:-}" = PROTECTED_PLANET ] || { echo "FAIL: Protected Planet boundaries are in a build that may become public"; fail=1; }
  elif [ "${SWITCHBACK_EXTRA:-}" = PROTECTED_PLANET ]; then echo "FAIL: Protected Planet boundaries were asked for but are not in this build"; fail=1; fi
  icon=$(plutil -extract CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName raw -o - "$plist" 2>/dev/null || true)
  printf '  %-28s %s\n' "icon name" "${icon:-MISSING}"
  [ -n "$icon" ] && [ -f "$app/Assets.car" ] || { echo "  icon files                   MISSING"; fail=1; }
  rm -rf "$tmp"
done
if [ "$fail" != 0 ]; then echo "IPA CHECK FAILED: do not install this file"; exit 1; fi
echo "IPA check passed"
