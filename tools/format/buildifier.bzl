"""The buildifier executable of buildifier_prebuilt's toolchain, as a plain file for `$(rlocationpath)`."""

def _buildifier_executable_impl(ctx):
    # The toolchain's tool itself rather than buildifier_prebuilt's `//:buildifier`, a wrapper script (a .bat on Windows)
    # that only finds the binary in its own runfiles tree.
    tool = ctx.toolchains["@buildifier_prebuilt//buildifier:toolchain"].tool
    return [DefaultInfo(files = depset([tool]), runfiles = ctx.runfiles(files = [tool]))]

buildifier_executable = rule(
    implementation = _buildifier_executable_impl,
    toolchains = [
        "@buildifier_prebuilt//buildifier:toolchain",
        # The tool is resolved for the exec platform; the default test toolchain makes that the target platform, the
        # one `bazel run` runs on (as buildifier_prebuilt does for its own rules).
        "@bazel_tools//tools/test:default_test_toolchain_type",
    ],
    doc = "Provides the buildifier binary of the host.",
)
