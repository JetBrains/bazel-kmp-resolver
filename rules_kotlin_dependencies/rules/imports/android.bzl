"""Default Android imports backed by rules_android.

These adapters keep the generated BUILD-file contract stable while delegating AAR import,
dependency providers, Android resources, and dependency-only libraries to ecosystem rules.
"""

load(
    "@rules_android//android:rules.bzl",
    _aar_import = "aar_import",
    _android_library = "android_library",
)

def aar_import(name, aar, source_jar = None, deps = None, exported_deps = None, **kwargs):
    """Imports an AAR using rules_android's standard Android and Java providers."""
    if deps == None:
        deps = []
    if exported_deps == None:
        exported_deps = []

    _aar_import(
        name = name,
        aar = aar,
        srcjar = source_jar,
        deps = deps,
        exports = exported_deps,
        **kwargs
    )

def android_library(name, deps = None, exported_deps = None, **kwargs):
    """Creates a dependency-only Android library and exports its dependency edges."""
    if deps == None:
        deps = []
    if exported_deps == None:
        exported_deps = []

    _android_library(
        name = name,
        exports = deps + exported_deps,
        **kwargs
    )
