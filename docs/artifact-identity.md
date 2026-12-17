# Sharing artifacts across installs

Two installs can resolve `com.example:logging:1.0` from different Maven repositories.
Production might serve the release while an experimental repository serves a patched
build. Both files are named `logging-1.0.jar`.

Previously, the group and filename determined the internal `http_file` repository.
If production supplied a SHA-1 digest and the experimental repository supplied SHA-512,
the hub could not compare them. Both installs used whichever file was registered first.

## Decision

The [repository name](../private/hub.bzl#L39) now includes the checksum algorithm and
full digest alongside the sanitized group and filename. The hub uses unpadded Base64url
so that distinct digest characters such as `+` and `/` remain distinct in Bazel names.
If the combined name would exceed 180 bytes (leaving headroom below POSIX `NAME_MAX`
for Bazel's canonical repo prefix and `.marker` suffix), only the sanitized prefix is
truncated and marked with `-` right before `.{integrity}`, keeping the full digest intact.
Bazel still verifies the download against the original integrity value.

For the same group and filename, the [two-install tests](../tests/hub_tests.bzl#L518)
cover these cases.

| Checksums | Result |
| --- | --- |
| Same algorithm and digest, different mirrors | Share one repository |
| Same algorithm, different digests | Keep separate repositories |
| Different algorithms | Keep separate repositories |

Different algorithms can cause two downloads of identical bytes. We accept that cost
so install order cannot silently select a different binary. Public labels such as
`@production//jvm:com_example_logging` and the lockfile format stay unchanged.
