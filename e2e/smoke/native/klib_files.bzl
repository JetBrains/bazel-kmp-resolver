"""A rule writing the klib file names of a library's KlibInfo, to check them without a Kotlin/Native compiler."""

load("@rules_kotlin_dependencies//:klib.bzl", "KlibInfo")

def _klib_files_impl(ctx):
    """Writes the sorted `compile_klibs` and `link_klibs` basenames of `library[KlibInfo]` to a text file.

    Args:
      ctx: Rule context (`ctx`) with a `library` attribute providing `KlibInfo`.

    Returns:
      A list containing `[DefaultInfo]` with the generated `<name>.txt` file.
    """
    info = ctx.attr.library[KlibInfo]
    output = ctx.actions.declare_file("{}.txt".format(ctx.label.name))
    lines = ["compile_klibs:"] + sorted([klib.basename for klib in info.compile_klibs.to_list()])
    lines += ["link_klibs:"] + sorted([klib.basename for klib in info.link_klibs.to_list()])
    ctx.actions.write(output, "{}\n".format("\n".join(lines)))
    return [DefaultInfo(files = depset([output]))]

klib_files = rule(
    implementation = _klib_files_impl,
    attrs = {"library": attr.label(providers = [KlibInfo], mandatory = True)},
    doc = "Writes the sorted file names of the compile and link klibs of `library`.",
)
