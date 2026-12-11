"""A fingerprint of the host C toolchain native-image links with, an input of the native image action.

It covers the compiler, the linker and, on macOS and Windows, the SDK. System libraries and headers (libc, zlib) are not
covered.
"""

_BUILD = """\
exports_files(
    ["fingerprint.txt"],
    visibility = ["@bazel_kmp_resolver//:__subpackages__"],
)
"""

def _stdout(repository_ctx, command):
    result = repository_ctx.execute(command)
    return result.stdout.strip() if result.return_code == 0 else "{} failed".format(" ".join(command))

def _watched(repository_ctx, path):
    """The real path of `path`, watched: the repository is fetched again when the file changes."""
    real = repository_ctx.path(path).realpath
    repository_ctx.watch(real)
    return str(real)

def _host_cc_impl(repository_ctx):
    os = repository_ctx.os.name.lower()
    if os.startswith("mac"):
        # Xcode or the command line tools: clang, its linker and the macOS SDK.
        sdk = _stdout(repository_ctx, ["xcrun", "--show-sdk-path"])
        lines = [
            _watched(repository_ctx, _stdout(repository_ctx, ["xcrun", "--find", "clang"])),
            _stdout(repository_ctx, ["xcrun", "clang", "--version"]),
            _watched(repository_ctx, _stdout(repository_ctx, ["xcrun", "--find", "ld"])),
            _watched(repository_ctx, "{}/SDKSettings.json".format(sdk)),
            _stdout(repository_ctx, ["xcrun", "--show-sdk-version"]),
        ]
    elif os.startswith("windows"):
        # MSVC and the Windows SDK are versioned directories in these variables, which .bazelrc forwards to the action.
        lines = [repository_ctx.getenv(name, "") for name in ["INCLUDE", "LIB", "LIBPATH"]]
    else:
        # gcc and the linker it runs, which is a separate package (binutils).
        gcc = repository_ctx.which("gcc")
        lines = ["no gcc"]
        if gcc:
            # An absolute path, or the bare name when gcc finds the linker on the PATH.
            ld_name = _stdout(repository_ctx, [str(gcc), "-print-prog-name=ld"])
            ld = repository_ctx.path(ld_name) if ld_name.startswith("/") else repository_ctx.which(ld_name)
            lines = [
                _watched(repository_ctx, gcc),
                _stdout(repository_ctx, [str(gcc), "--version"]),
                _watched(repository_ctx, ld) if ld else "no ld",
                _stdout(repository_ctx, [str(ld), "--version"]) if ld else "",
            ]
    repository_ctx.file("fingerprint.txt", "\n".join(lines) + "\n")
    repository_ctx.file("BUILD.bazel", _BUILD)

_host_cc_repository = repository_rule(
    implementation = _host_cc_impl,
    configure = True,
    local = True,
    doc = "Describes the C compiler, the linker and (on macOS and Windows) the SDK of the host in `fingerprint.txt`, which changes when they are upgraded.",
)

def _host_cc_extension_impl(module_ctx):
    _host_cc_repository(name = "host_cc")
    return module_ctx.extension_metadata(reproducible = True)

host_cc = module_extension(implementation = _host_cc_extension_impl)
