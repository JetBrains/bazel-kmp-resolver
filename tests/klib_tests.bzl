"""Analysis tests of klib_import: what ends up in the compile and the link klibs."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//:klib.bzl", "KlibInfo", "klib_import")

def _basenames(files):
    """Returns the sorted basenames of a `depset` of `File` objects.

    Args:
      files: `depset[File]` to extract basenames from.

    Returns:
      A sorted list of filename strings.
    """
    return sorted([file.basename for file in files.to_list()])

def _klib_import_test_impl(ctx):
    """Verifies that both `compile_klibs` and `link_klibs` include direct and transitive deps and exports.

    Args:
      ctx: Analysis test rule context (`ctx`) whose `target_under_test` provides `KlibInfo`.

    Returns:
      `analysistest.end(env)` provider list.
    """
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[KlibInfo]
    expected = ["dep.klib", "dep_dep.klib", "exported.klib", "exported_export.klib", "lib.klib"]
    asserts.equals(env, expected, _basenames(info.compile_klibs))
    asserts.equals(env, expected, _basenames(info.link_klibs))
    return analysistest.end(env)

klib_import_test = analysistest.make(_klib_import_test_impl)

def klib_test_suite(name):
    """The klib_import graph under test and its test.

    Args:
      name: the name of the test.
    """
    klib_import(name = "exported_export", klibs = ["testdata/exported_export.klib"], tags = ["manual"])
    klib_import(name = "exported", klibs = ["testdata/exported.klib"], exports = [":exported_export"], tags = ["manual"])
    klib_import(name = "dep_dep", klibs = ["testdata/dep_dep.klib"], tags = ["manual"])
    klib_import(name = "dep", klibs = ["testdata/dep.klib"], deps = [":dep_dep"], tags = ["manual"])
    klib_import(name = "lib", klibs = ["testdata/lib.klib"], deps = [":dep"], exports = [":exported"], tags = ["manual"])
    klib_import_test(name = name, target_under_test = ":lib")
