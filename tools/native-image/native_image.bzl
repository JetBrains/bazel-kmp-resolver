"""The GraalVM toolchain and the rule building the native image of a fat jar with it."""

def _quote_for_argfile(arg):
    # The driver tokenizes @argfiles like the `java` launcher does: within double quotes a backslash escapes the next
    # character, so backslashes (Windows path separators) and double quotes must be escaped.
    return "\"{}\"".format(arg.replace("\\", "\\\\").replace("\"", "\\\""))

def _native_image_resources(_os, _num_inputs):
    # The image build is memory hungry (several GB) and parallelises over the cores.
    return {"cpu": 4, "memory": 8192}

GRAALVM_TOOLCHAIN_TYPE = "//tools/native-image:toolchain_type"

def _graalvm_toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(
        home = ctx.files.home,
        native_image = ctx.executable.native_image,
        platform = ctx.attr.platform,
    )]

graalvm_toolchain = rule(
    implementation = _graalvm_toolchain_impl,
    attrs = {
        "home": attr.label(allow_files = True, cfg = "exec", mandatory = True, doc = "The files of the whole GraalVM home, inputs of the action."),
        "native_image": attr.label(allow_single_file = True, cfg = "exec", executable = True, mandatory = True, doc = "The native-image launcher of the GraalVM."),
        "platform": attr.string(mandatory = True, doc = "`<os>-<arch>` of the platform the GraalVM runs on and builds images for, the suffix of the image."),
    },
    doc = """A GraalVM. native-image cannot cross-compile, so register it with a `toolchain` that has the same
`exec_compatible_with` and `target_compatible_with`.""",
)

def _native_image_impl(ctx):
    graalvm = ctx.toolchains[GRAALVM_TOOLCHAIN_TYPE]
    suffix = graalvm.platform
    is_windows = suffix.startswith("windows")
    name = "{}-{}".format(ctx.attr.binary_name, suffix)
    binary = ctx.actions.declare_file("{}.exe".format(name) if is_windows else name)
    native_image = graalvm.native_image

    argfile = ctx.actions.declare_file("native-image-{}.args".format(suffix))
    ctx.actions.write(argfile, "\n".join([_quote_for_argfile(arg) for arg in [
        # Mitigate https://nvd.nist.gov/vuln/detail/CVE-2026-114938 in the builder JVM.
        "-J-XX:-UseBASE64Intrinsics",
        # No `--no-fallback` (the former build passed it): GraalVM 25 deprecated it, it has no effect anymore.
        "-O3",
        "-cp",
        ctx.file.jar.path,
        "-o",
        # Without the extension: Graal appends `.exe` itself.
        binary.path[:-len(".exe")] if is_windows else binary.path,
        ctx.attr.main_class,
    ]]))

    # The GraalVM home is the parent of the directory with the launcher. The path is relative to the execution root,
    # which is the working directory of the action (and of the no-sandbox native-image process).
    java_home = native_image.dirname.rpartition("/")[0]
    if is_windows:
        executable = "cmd.exe"

        # cmd treats a forward slash in the unquoted command as a switch.
        arguments = ["/c", native_image.path.replace("/", "\\"), "@{}".format(argfile.path)]
    else:
        executable = native_image
        arguments = ["@{}".format(argfile.path)]

    ctx.actions.run(
        outputs = [binary],
        inputs = [ctx.file.jar, argfile, ctx.file._host_cc] + graalvm.home,
        tools = [native_image],
        executable = executable,
        arguments = arguments,
        env = {"JAVA_HOME": java_home},
        mnemonic = "GraalNativeImage",
        progress_message = "Building native image %{output}",
        # native-image drives the host C toolchain (Xcode clang on macOS, gcc and zlib on Linux, MSVC on Windows) and
        # reads the SDK and the compiler from their system locations, so it cannot run in a sandbox. The action gets
        # Bazel's default shell environment: the fixed PATH of `--incompatible_strict_action_env` (the default,
        # /bin:/usr/bin:/usr/local/bin, where cc and gcc are) plus the variables of `--action_env` (on Windows,
        # INCLUDE, LIB, LIBPATH and PATH of the Visual Studio environment, see .bazelrc).
        use_default_shell_env = True,
        # The host C toolchain itself is not an input of the action, only its fingerprint (`@host_cc`): the image is
        # rebuilt when the compiler, the linker or (on macOS and Windows) the SDK is upgraded, but not when a system
        # library or header changes (libc, zlib), which needs `bazel clean`. For the same reason the image must not
        # leave the machine it was built on: `no-cache` keeps it out of the remote and the disk cache.
        execution_requirements = {
            "no-cache": "1",
            "no-remote-exec": "1",
            "no-sandbox": "1",
        },
        resource_set = _native_image_resources,
    )
    return [DefaultInfo(files = depset([binary]), executable = binary)]

native_image = rule(
    implementation = _native_image_impl,
    attrs = {
        "binary_name": attr.string(mandatory = True, doc = "The output is `<binary_name>-<os>-<arch>[.exe]`."),
        "jar": attr.label(allow_single_file = [".jar"], mandatory = True, doc = "The fat jar."),
        "main_class": attr.string(mandatory = True),
        "_host_cc": attr.label(allow_single_file = True, default = "@host_cc//:fingerprint.txt"),
    },
    toolchains = [GRAALVM_TOOLCHAIN_TYPE],
    executable = True,
    doc = "Runs native-image of the GraalVM toolchain on a fat jar, for the platform the GraalVM runs on.",
)
