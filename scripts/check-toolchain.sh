#!/bin/sh
# Fails unless the host meets the minimum supported environment:
# macOS 27.3 or later and Xcode 27.3 or later (Swift 6.4).
set -eu
version_at_least() {
    [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n 1)" = "$2" ]
}
macos=$(sw_vers -productVersion)
xcode=$(xcodebuild -version | awk 'NR == 1 { print $2 }')
status=0
if ! version_at_least "$macos" 27.3; then
    echo "macOS $macos is older than the required 27.3." >&2
    status=1
fi
if ! version_at_least "$xcode" 27.3; then
    echo "Xcode $xcode is older than the required 27.3." >&2
    status=1
fi
[ "$status" -eq 0 ] && echo "macOS $macos and Xcode $xcode meet the minimum (27.3)."
exit "$status"
