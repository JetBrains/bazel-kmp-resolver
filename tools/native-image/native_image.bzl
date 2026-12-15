"""Builds the GraalVM native image of a fat jar with the GraalVM of the host."""

def _quote_for_argfile(arg):
    # The driver tokenizes @argfiles like the `java` launcher does: within double quotes a backslash escapes the next
    # character, so backslashes (Windows path separators) and double quotes must be escaped.
    return "\"{}\"".format(arg.replace("\\", "\\\\").replace("\"", "\\\""))

def _native_image_resources(_os, _num_inputs):
    # The image build is memory hungry (several GB) and parallelises over the cores.
    return {"cpu": 4, "memory": 8192}

def _platform_suffix(ctx):
    os = None
    cpu = None
    for name, constraint in [("linux", ctx.attr._linux), ("macos", ctx.attr._macos), ("windows", ctx.attr._windows)]:
        if ctx.target_platform_has_constraint(constraint[platform_common.ConstraintValueInfo]):
            os = name
    for name, constraint in [("x64", ctx.attr._x86_64), ("arm64", ctx.attr._aarch64)]:
        if ctx.target_platform_has_constraint(constraint[platform_common.ConstraintValueInfo]):
            cpu = name
    if os == None or cpu == None:
        fail("native-image is not supported on the target platform (os {}, cpu {})".format(os, cpu))
    return "{}-{}".format(os, cpu), os == "windows"

def _native_image_impl(ctx):
    suffix, is_windows = _platform_suffix(ctx)
    name = "{}-{}".format(ctx.attr.binary_name, suffix)
    binary = ctx.actions.declare_file("{}.exe".format(name) if is_windows else name)
    native_image = ctx.file.native_image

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
        inputs = depset([ctx.file.jar, argfile], transitive = [ctx.attr.home[DefaultInfo].files]),
        tools = [native_image],
        executable = executable,
        arguments = arguments,
        env = {"JAVA_HOME": java_home},
        mnemonic = "GraalNativeImage",
        progress_message = "Building native image %{output}",
        # The host C compiler, headers and SDK are outside the action inputs. Run locally with
        # the MSVC environment from .bazelrc on Windows and keep the result out of shared caches.
        use_default_shell_env = True,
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
        "jar": attr.label(allow_single_file = [".jar"], mandatory = True, doc = "The fat jar."),
        "main_class": attr.string(mandatory = True),
        "binary_name": attr.string(mandatory = True, doc = "The output is `<binary_name>-<os>-<arch>[.exe]`."),
        "native_image": attr.label(allow_single_file = True, mandatory = True, doc = "The native-image launcher of the GraalVM of the host."),
        "home": attr.label(allow_files = True, mandatory = True, doc = "The files of the whole GraalVM home, inputs of the action."),
        "_linux": attr.label(default = "@platforms//os:linux"),
        "_macos": attr.label(default = "@platforms//os:macos"),
        "_windows": attr.label(default = "@platforms//os:windows"),
        "_x86_64": attr.label(default = "@platforms//cpu:x86_64"),
        "_aarch64": attr.label(default = "@platforms//cpu:aarch64"),
    },
    executable = True,
    doc = "Runs GraalVM native-image on a fat jar.",
)
