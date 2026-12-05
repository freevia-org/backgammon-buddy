#!/bin/bash
# Flutter uses xcrun to run xcodebuild but does not expose -derivedDataPath.
# Give project builds their own external DerivedData; leave other xcrun tools
# and xcodebuild queries without a scheme unchanged.
set -euo pipefail
: "${BGB_BUILD_TEMP:?Dedicated iOS build storage is required}"
if [ "${1:-}" = xcodebuild ]; then
  project=false
  scheme=false
  derived=false
  for arg in "$@"; do
    case "$arg" in
      -project|-workspace) project=true ;;
      -scheme) scheme=true ;;
      -derivedDataPath) derived=true ;;
    esac
  done
  if [ "$project" = true ] && [ "$scheme" = true ] && [ "$derived" = false ]; then
    shift
    exec /usr/bin/xcrun xcodebuild -derivedDataPath "$BGB_BUILD_TEMP/FlutterDerivedData" "$@"
  fi
fi
exec /usr/bin/xcrun "$@"
