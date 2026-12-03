# Resolution caching through module extension facts

Resolutions run inside the `kmp` extension's evaluation and are persisted through Bazel's module
extension facts: a later evaluation with the same inputs reuses the stored manifest JSON and never
runs the resolver.

## What is stored, and where

Each fresh resolution is stored in `MODULE.bazel.lock` (top-level `facts` section) under a key
carrying everything that determines the stored value — the fact key, built in `rules/facts.bzl`:

- the facts schema and manifest schema versions,
- the install's name, dependencies, platforms, repositories, substitutions, npm overrides, npm registry,
- the resolver URL, execution host, and declared checksum,
- the pinned Node.js version and archive checksums, including bundled npm, for `wasmjs`.

The value holds the resolver's manifest JSON, rendered into the per-platform hub repositories. For a local file URL,
the fact stores manifests under the binary's SHA-256 so replacing the file cannot reuse a stale result.

## When the resolver runs again

A changed dependency declaration, tool pin, URL, checksum, local binary, or schema can cause a fact miss. Bazel
watches the selected local file URL and computes its checksum with the pinned Coreutils executable. A remote
fact hit uses the manifest directly, with no resolver or Node.js/npm download or execution.
`fetch_sources`, import-rule labels, and credentials can change independently of the resolution fact.

## What survives what

- `bazel clean`, `bazel clean --expunge`: facts survive in the lockfile. A fact miss resolves against the
  configured repositories with a fresh Maven cache in the extension's working directory.
- Extension code changes keep existing facts. Key schema changes invalidate them.
- Delete `MODULE.bazel.lock` and run `bazel clean --expunge` to clear both the workspace and Bazel's
  hidden lockfile copies.

## Hosts

Bazel tracks extension evaluations separately for each OS and architecture. Resolver facts are host-specific and
include that host's selected URL and declared checksum, so one host never reuses another host's resolver result.
Checksums are optional; remote URLs without a checksum are not integrity-verified, so their contents should remain
immutable. Local file URLs are watched and keyed by their actual contents.
