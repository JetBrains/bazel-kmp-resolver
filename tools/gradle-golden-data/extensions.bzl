"""The pinned Gradle distribution `bazel run //tools/gradle-golden-data` runs the Gradle test projects with."""

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")

_GRADLE_VERSION = "9.8.0"

_BUILD = """\
# The whole distribution: the launchers need `lib/` next to them.
filegroup(
    name = "dist",
    srcs = glob(["**"]),
    visibility = ["@bazel_kmp_resolver//tools/gradle-golden-data:__pkg__"],
)

exports_files(
    ["bin/gradle", "bin/gradle.bat"],
    visibility = ["@bazel_kmp_resolver//tools/gradle-golden-data:__pkg__"],
)
"""

def _gradle_impl(module_ctx):
    http_archive(
        name = "gradle",
        url = "https://services.gradle.org/distributions/gradle-{}-bin.zip".format(_GRADLE_VERSION),
        # From https://services.gradle.org/distributions/gradle-9.8.0-bin.zip.sha256
        sha256 = "bafd5ce9cfaea0fbccfdc8439a1ac42fbd4cd9c89dc9a988228d8a2639a58e6c",
        strip_prefix = "gradle-{}".format(_GRADLE_VERSION),
        build_file_content = _BUILD,
    )
    return module_ctx.extension_metadata(reproducible = True)

gradle = module_extension(implementation = _gradle_impl)
