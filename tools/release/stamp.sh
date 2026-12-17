#!/usr/bin/env bash
# Stamps a release into the sources of this repository, so that the released rules default to the resolver of the same
# release: the module version in MODULE.bazel, and the version and the sha256 of the five binaries in
# private/resolver_release.bzl.
#
#   tools/release/stamp.sh [--pin-only] <version> <directory with the bazel-kmp-resolver-<os>-<arch>[.exe] binaries>
#
# --pin-only only stamps private/resolver_release.bzl: on main after a release, so that the sources default to it.
set -euo pipefail

pin_only=false
if [ "${1:-}" = --pin-only ]; then
  pin_only=true
  shift
fi
if [ $# -ne 2 ]; then
  echo "Usage: $0 [--pin-only] <version> <binaries directory>" >&2
  exit 2
fi
version="$1"
# The tag format of publish.yml; checked before anything is written.
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+([.-][0-9A-Za-z]+)*)?$ ]]; then
  echo "The version must look like 1.2.3 or 1.2.3-rc.1: $version" >&2
  exit 2
fi
binaries="$(cd "$2" && pwd)"
cd "$(dirname "$0")/../.."

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d ' ' -f 1
}

release_bzl="$(
  echo '"""The resolver release the extension downloads by default. Stamped by tools/release/stamp.sh when releasing."""'
  echo
  echo 'visibility(["//..."])'
  echo
  echo "RESOLVER_VERSION = \"$version\""
  echo
  echo "RESOLVER_SHA256 = {"
  for host in linux_arm64 linux_x64 macos_arm64 macos_x64 windows_x64; do
    # Release assets retain their original hyphenated filenames.
    binary="$binaries/bazel-kmp-resolver-${host/_/-}"
    if [ "$host" = windows_x64 ]; then binary="$binary.exe"; fi
    if [ ! -f "$binary" ]; then
      echo "Missing $binary" >&2
      exit 1
    fi
    echo "    \"$host\": \"$(sha256 "$binary")\","
  done
  echo "}"
)"
echo "$release_bzl" > private/resolver_release.bzl
if [ "$pin_only" = true ]; then
  echo "Stamped $version into private/resolver_release.bzl."
  exit 0
fi

# The `version` of the `module(...)` call, the first `version = ` of MODULE.bazel.
VERSION="$version" perl -0pi -e 's/^(module\((?:\n[^\n]*?)*?\n    version = )"[^"]*"/$1"$ENV{VERSION}"/m' MODULE.bazel
if ! grep -q "^    version = \"$version\"," MODULE.bazel; then
  echo "Could not stamp the module version into MODULE.bazel." >&2
  exit 1
fi
echo "Stamped $version into MODULE.bazel and private/resolver_release.bzl."
