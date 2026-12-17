"""Kotlin/Native libraries (klibs) as targets: `KlibInfo` and `klib_import`.

Compilation and linking both need the full dependency graph to resolve the libraries named in KLIB manifests.
Separate depsets allow future compilations to use header KLIBs while linking still uses full KLIBs.
The hub package identifies the Kotlin/Native target.
"""

KlibInfo = provider(
    doc = "The klibs of a Kotlin/Native library and of its dependencies.",
    fields = {
        "compile_klibs": "depset of compile klibs for this library and all its transitive dependencies and exports.",
        "link_klibs": "depset of the full klibs (C-interop klibs included) of the whole transitive closure, for linking.",
    },
)

def _klib_import_impl(ctx):
    """Collects direct and transitive klibs from `klibs`, `deps`, and `exports` into `DefaultInfo` and `KlibInfo`.

    Args:
      ctx: Rule context (`ctx`) with `klibs`, `deps`, and `exports` attributes.

    Returns:
      A list of `[DefaultInfo, KlibInfo]` providers.
    """
    dependencies = [dep[KlibInfo] for dep in ctx.attr.deps + ctx.attr.exports]
    klibs = ctx.files.klibs
    return [
        DefaultInfo(files = depset(klibs)),
        KlibInfo(
            compile_klibs = depset(klibs, transitive = [info.compile_klibs for info in dependencies]),
            link_klibs = depset(klibs, transitive = [info.link_klibs for info in dependencies]),
        ),
    ]

klib_import = rule(
    implementation = _klib_import_impl,
    attrs = {
        "deps": attr.label_list(providers = [KlibInfo], doc = "The implementation dependencies of this library."),
        "exports": attr.label_list(providers = [KlibInfo], doc = "The libraries that are part of the API of this one."),
        "klibs": attr.label_list(allow_files = [".klib"], doc = "The klibs of the library, C-interop klibs included."),
    },
    doc = "A prebuilt Kotlin/Native library; without klibs (kotlin-stdlib ships with the compiler) it forwards its deps.",
    provides = [KlibInfo],
)
