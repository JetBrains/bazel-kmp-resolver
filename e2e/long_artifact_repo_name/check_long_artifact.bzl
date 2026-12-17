"""Helpers and analysis tests for long artifact repository name truncation."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_java//java/common:java_info.bzl", "JavaInfo")

# POSIX NAME_MAX (255 bytes) for Bazel's `@<canonical_repo_name>.marker` file.
_POSIX_NAME_MAX = 255
_MARKER_OVERHEAD = len("@.marker")

def _source_jars_impl(ctx):
    """Exposes `ctx.attr.library[JavaInfo].source_jars` as default output files.

    Args:
      ctx: Rule context (`ctx`) with a `library` attribute providing `JavaInfo`.

    Returns:
      A list containing `[DefaultInfo]` with the library's source jars.
    """
    return [DefaultInfo(files = depset(ctx.attr.library[JavaInfo].source_jars))]

source_jars = rule(
    implementation = _source_jars_impl,
    attrs = {"library": attr.label(providers = [JavaInfo], mandatory = True)},
    doc = "Exposes the `JavaInfo.source_jars` of `library` as default outputs.",
)

def _check_truncated_repo_test_impl(ctx):
    """Verifies that long runtime and source JAR repository names stay within POSIX `NAME_MAX` with truncation markers.

    Args:
      ctx: Analysis test rule context (`ctx`) whose `target_under_test` provides `JavaInfo`.

    Returns:
      `analysistest.end(env)` provider list.
    """
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[JavaInfo]
    class_jars = info.runtime_output_jars
    src_jars = info.source_jars

    asserts.equals(env, 1, len(class_jars), "Expected one direct runtime JAR")
    asserts.equals(env, 1, len(src_jars), "Expected one direct source JAR (fetch_sources = True)")

    for jar in class_jars + src_jars:
        repo_name = jar.owner.repo_name
        marker_len = len(repo_name) + _MARKER_OVERHEAD
        asserts.true(
            env,
            marker_len <= _POSIX_NAME_MAX,
            "Marker filename for {} is {} bytes (> {})".format(repo_name, marker_len, _POSIX_NAME_MAX),
        )
        asserts.true(
            env,
            "-.sha512-" in repo_name,
            "Expected truncated repository name with '-.sha512-' marker, got: {}".format(repo_name),
        )

    return analysistest.end(env)

check_truncated_repo_test = analysistest.make(_check_truncated_repo_test_impl)
