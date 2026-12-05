#!/bin/bash
# Flutter uses xcrun to run xcodebuild but does not expose -derivedDataPath.
# Give project builds their own external DerivedData; leave other xcrun tools
# and xcodebuild queries without a scheme unchanged.
set -euo pipefail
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
  if [ "$project" = true ] && [ "$scheme" = false ]; then
    echo 'Project/workspace invocation lacks a scheme; refusing unverified DerivedData routing.' >&2
    exit 1
  fi
  if [ "$project" = true ] && [ "$derived" = true ]; then
    echo 'Project/workspace invocation supplies its own DerivedData path; refusing unverified routing.' >&2
    exit 1
  fi
  if [ "$project" = true ] && [ "$scheme" = true ]; then
    : "${BGB_BUILD_TEMP:?Dedicated iOS build storage is required}"
    shift
    exec /usr/bin/xcrun xcodebuild -derivedDataPath "$BGB_BUILD_TEMP/FlutterDerivedData" "$@"
  fi
else
  # Do not silently allow an unrecognized xcrun option before xcodebuild.
  for arg in "$@"; do
    if [ "$arg" = xcodebuild ]; then
      echo 'Unexpected xcrun xcodebuild invocation; refusing unverified DerivedData routing.' >&2
      exit 1
    fi
  done
fi
exec /usr/bin/xcrun "$@"
