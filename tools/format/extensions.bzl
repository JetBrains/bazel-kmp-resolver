"""The pinned ktfmt native binaries (ktfmt publishes none for linux-arm64 and macos-x64)."""

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")

_KTFMT_VERSION = "0.65"

# sha256 values from the .sha256 assets of https://github.com/Kotlin/ktfmt/releases/tag/v0.65
_ARCHIVES = {
    "linux_x64": struct(
        platform = "linux-x86_64",
        extension = "tar.gz",
        sha256 = "3684327b092db9b76fffcb9525decf73f8331ed17e00ce3232769c11cd36d352",
        executable = "ktfmt",
    ),
    "macos_arm64": struct(
        platform = "macos-aarch64",
        extension = "tar.gz",
        sha256 = "d10ec46dadc4ae19e5b8ddc72d10ce45e5be35d632ce9e73c9b8a59d2147fb85",
        executable = "ktfmt",
    ),
    "windows_x64": struct(
        platform = "windows-x86_64",
        extension = "zip",
        sha256 = "3286d659fa8df6a480e3b53ca4a30d9321c372286c46b8d74556b434189bee5f",
        executable = "ktfmt.exe",
    ),
}

KTFMT_PLATFORMS = _ARCHIVES.keys()

# Only //tools/format uses the binary. The main repository by its module name, which the repositories of the module's
# own extensions see.
_BUILD = """\
# Not `ktfmt`, which is the executable itself outside of Windows.
filegroup(
    name = "binary",
    srcs = ["{executable}"],
    visibility = ["@rules_kotlin_dependencies//tools/format:__pkg__"],
)
"""

def _ktfmt_impl(module_ctx):
    for platform, archive in _ARCHIVES.items():
        directory = "ktfmt-{}-{}".format(archive.platform, _KTFMT_VERSION)
        http_archive(
            name = "ktfmt_{}".format(platform),
            url = "https://github.com/Kotlin/ktfmt/releases/download/v{v}/{d}.{e}".format(
                v = _KTFMT_VERSION,
                d = directory,
                e = archive.extension,
            ),
            sha256 = archive.sha256,
            strip_prefix = directory,
            build_file_content = _BUILD.format(executable = archive.executable),
        )
    return module_ctx.extension_metadata(reproducible = True)

ktfmt = module_extension(implementation = _ktfmt_impl)
