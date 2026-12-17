#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."

# Native Image needs a C compiler, linker and zlib headers.
if ! command -v gcc >/dev/null 2>&1 || ! dpkg -s build-essential zlib1g-dev >/dev/null 2>&1; then
  echo 'Installing native build prerequisites...'
  sudo apt-get update
  sudo apt-get install -y build-essential zlib1g-dev
fi

# Bazel is provided by Bazelisk, which resolves the version pinned in .bazelversion.
if ! command -v bazel >/dev/null 2>&1; then
  # Update both Linux checksums when bumping .bazeliskversion.
  bazelisk_version="v$(<.bazeliskversion)"
  case "$(uname -m)" in
    x86_64 | amd64)
      bazelisk_arch=amd64
      bazelisk_sha256=37c6c243a5a0d2cb6a16a74012c108c47ae9eb5c0455251881e66e7f393a4ce1
      ;;
    aarch64 | arm64)
      bazelisk_arch=arm64
      bazelisk_sha256=202bd85dfd6b427187ffa0cf4892dbae7796ddd37a66f69c75519260492c4aaf
      ;;
    *)
      echo "Unsupported architecture for Bazelisk: $(uname -m)" >&2
      exit 1
      ;;
  esac
  echo "Installing Bazelisk $bazelisk_version as bazel..."
  bazelisk_tmp="$(mktemp)"
  curl -fsSL -o "$bazelisk_tmp" \
    "https://github.com/bazelbuild/bazelisk/releases/download/$bazelisk_version/bazelisk-linux-$bazelisk_arch"
  echo "$bazelisk_sha256  $bazelisk_tmp" | sha256sum -c -
  sudo install -m 0755 "$bazelisk_tmp" /usr/local/bin/bazel
  rm -f "$bazelisk_tmp"
fi

healthcheck() {
  echo 'Running Kotlin tests to verify the resolver and prime dependencies...'
  bazel test //...
  echo 'Fetching the GraalVM archives of all platforms...'
  bazel fetch //tools/native-image:all_graalvm_archives
  echo 'Building and testing the GraalVM native image...'
  bazel build //resolver:native_image
  bazel test //resolver:native_image_test
  echo 'Environment checks completed.'
}

if [ "${AIR_STARTUP_MODE:-}" = warmup ]; then
  healthcheck
fi
