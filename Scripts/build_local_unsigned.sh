#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
profile="${1:-unsigned}"

case "$profile" in
  unsigned)
    scheme="PTSpeed-Unsigned"
    configuration="Debug-Unsigned"
    ;;
  free)
    scheme="PTSpeed-Free"
    configuration="Debug-Free"
    ;;
  *)
    echo "Usage: $0 [unsigned|free]" >&2
    exit 2
    ;;
esac

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "xcodebuild is required." >&2
  exit 127
fi

cd "$repo_root"
exec xcodebuild \
  -workspace CrazyDashboard.xcworkspace \
  -scheme PTSpeed \
  -configuration Debug \
  -destination 'generic/platform=iOS' \
  -xcconfig "$xcconfig" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY= \
  CODE_SIGN_ENTITLEMENTS= \
  DEVELOPMENT_TEAM= \
  build
