"""The ktfmt toolchain: the native ktfmt binary of the platform `bazel run //tools/format` runs on."""

KTFMT_TOOLCHAIN_TYPE = "//tools/format:ktfmt_toolchain_type"

def _ktfmt_toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(ktfmt = ctx.file.ktfmt)]

ktfmt_toolchain = rule(
    implementation = _ktfmt_toolchain_impl,
    attrs = {
        "ktfmt": attr.label(allow_single_file = True, mandatory = True, doc = "The native ktfmt binary."),
    },
    doc = "A ktfmt binary, to be registered with `toolchain` for the platform it runs on.",
)

def _ktfmt_executable_impl(ctx):
    tool = ctx.toolchains[KTFMT_TOOLCHAIN_TYPE].ktfmt
    return [DefaultInfo(files = depset([tool]), runfiles = ctx.runfiles(files = [tool]))]

ktfmt_executable = rule(
    implementation = _ktfmt_executable_impl,
    toolchains = [KTFMT_TOOLCHAIN_TYPE],
    doc = "Provides the ktfmt binary of the target platform as a plain file for `$(rlocationpath)`.",
)
