"""The GraalVM distributions native-image is built with, one repository per platform."""

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")

# `strip_prefix` leads to the GraalVM home inside the archive, so the home is the root of the repository; `native_image`
# is the launcher relative to it. Only the archive of the host is downloaded, the other repositories are fetched on demand
# (see tools/native-image/BUILD.bazel, `:all_graalvm_archives`).
_GRAALVM_ARCHIVES = [
    struct(
        name = "linux_x64",
        url = "https://gds.oracle.com/download/graal/25i5/archive/graalvm-jdk-25i5-25.0.5.0.3_linux-x64_bin.tar.gz",
        sha256 = "90582f405cb89a825a43297cdacc7f427ce04039a249f5f0fc75c95b50600b08",
        strip_prefix = "graalvm-25.5.5.0.3+1.1",
        native_image = "bin/native-image",
    ),
    struct(
        name = "linux_arm64",
        url = "https://gds.oracle.com/download/graal/25i5/archive/graalvm-jdk-25i5-25.0.5.0.3_linux-aarch64_bin.tar.gz",
        sha256 = "c4e423cdbf21963329d4fb7846fdc2236dcd9cb3e996484d06c3b6d363b58a83",
        strip_prefix = "graalvm-25.5.5.0.3+1.1",
        native_image = "bin/native-image",
    ),
    # GraalVM 25.0.1 is the last release supporting macOS x64.
    struct(
        name = "macos_x64",
        url = "https://download.oracle.com/graalvm/25/archive/graalvm-jdk-25.0.1_macos-x64_bin.tar.gz",
        sha256 = "a762ca1d9a163e32790b9286f3af4c16369729ff27999d8dbab60d7be16cff2f",
        strip_prefix = "graalvm-jdk-25.0.1+8.1/Contents/Home",
        native_image = "bin/native-image",
    ),
    struct(
        name = "macos_arm64",
        url = "https://gds.oracle.com/download/graal/25i5/archive/graalvm-jdk-25i5-25.0.5.0.3_macos-aarch64_bin.tar.gz",
        sha256 = "3c51d8ef62c63eb8454727f32d67aaff39afabe4c90b3c811c11547029c10819",
        strip_prefix = "graalvm-25.5.5.0.3+1.1/Contents/Home",
        native_image = "bin/native-image",
    ),
    struct(
        name = "windows_x64",
        url = "https://gds.oracle.com/download/graal/25i5/archive/graalvm-jdk-25i5-25.0.5.0.3_windows-x64_bin.zip",
        sha256 = "dc28ad6ea38a24768c10571b47fbee84318f0f0c64883237efbba26cfc5cede0",
        strip_prefix = "graalvm-25.5.5.0.3+1.1",
        native_image = "bin/native-image.cmd",
    ),
]

# Only //tools/native-image uses the GraalVM. The main repository by its module name, which the repositories of the
# module's own extensions see.
_BUILD = """\
package(default_visibility = ["@bazel_kmp_resolver//tools/native-image:__pkg__"])

# The whole GraalVM home, so that the native image is rebuilt when the GraalVM changes.
filegroup(
    name = "home",
    srcs = glob(["**"], exclude = ["**/* *"]),
)

# The launcher; an alias, unlike a filegroup, is executable.
alias(
    name = "native_image",
    actual = "{native_image}",
)
"""

def _graalvm_impl(module_ctx):
    for archive in _GRAALVM_ARCHIVES:
        http_archive(
            name = "graalvm_{}".format(archive.name),
            url = archive.url,
            sha256 = archive.sha256,
            strip_prefix = archive.strip_prefix,
            build_file_content = _BUILD.format(native_image = archive.native_image),
        )
    return module_ctx.extension_metadata(reproducible = True)

graalvm = module_extension(implementation = _graalvm_impl)
