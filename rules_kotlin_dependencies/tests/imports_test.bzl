"""Analysis tests of the default klib and WasmJS import rules."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//rules/imports:klib.bzl", "KlibInfo", "klib_import", "klib_library")
load("//rules/imports:wasmjs.bzl", "WasmJsInfo", "wasmjs_import", "wasmjs_library")

def _basenames(files):
    return sorted([file.basename for file in files])

def _klib_leaf_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[KlibInfo]

    asserts.equals(env, "leaf_a.klib", info.klib.basename)
    asserts.equals(env, "leaf_a-sources.jar", info.source_jar.basename)
    asserts.equals(env, "ios_arm64", info.konan_target)
    asserts.false(env, hasattr(info, "deps"))
    asserts.false(env, hasattr(info, "exported_deps"))
    asserts.equals(env, ["leaf_a.klib"], _basenames(info.transitive_klibs.to_list()))
    asserts.equals(
        env,
        ["leaf_a-sources.jar", "leaf_a.klib"],
        _basenames(target[DefaultInfo].files.to_list()),
    )
    return analysistest.end(env)

def _klib_library_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[KlibInfo]

    asserts.equals(env, None, info.klib)
    asserts.equals(env, None, info.source_jar)
    asserts.equals(env, None, info.konan_target)
    asserts.equals(
        env,
        ["leaf_a.klib", "leaf_b.klib", "mid_dep.klib", "mid_exported.klib"],
        _basenames(info.transitive_klibs.to_list()),
    )
    asserts.equals(
        env,
        ["leaf_a-sources.jar", "leaf_a.klib", "leaf_b.klib", "mid_dep.klib", "mid_exported.klib"],
        _basenames(target[DefaultInfo].files.to_list()),
    )
    return analysistest.end(env)

def _klib_transitive_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[KlibInfo]

    asserts.equals(env, "top.klib", info.klib.basename)
    asserts.equals(env, None, info.source_jar)
    asserts.equals(env, "ios_arm64", info.konan_target)
    asserts.equals(
        env,
        ["leaf_a.klib", "leaf_b.klib", "mid_dep.klib", "mid_exported.klib", "top.klib"],
        _basenames(info.transitive_klibs.to_list()),
    )
    asserts.equals(
        env,
        ["extra.txt", "leaf_a-sources.jar", "leaf_a.klib", "leaf_b.klib", "mid_dep.klib", "mid_exported.klib", "top.klib"],
        _basenames(target[DefaultInfo].files.to_list()),
    )
    return analysistest.end(env)

def _klib_exported_to_dep_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[KlibInfo]

    asserts.equals(
        env,
        ["leaf_b.klib", "mid_dep.klib", "top_exported.klib"],
        _basenames(info.transitive_klibs.to_list()),
    )
    return analysistest.end(env)

def _wasmjs_library_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[WasmJsInfo]

    asserts.equals(env, None, info.klib)
    asserts.equals(env, None, info.source_jar)
    asserts.equals(env, {}, info.npm_packages)
    asserts.equals(
        env,
        ["wasm_leaf_a.klib", "wasm_leaf_b.klib", "wasm_mid_dep.klib", "wasm_mid_exported.klib"],
        _basenames(info.transitive_klibs.to_list()),
    )
    transitive_npm = dict(info.transitive_npm_packages.to_list())
    asserts.equals(env, ["pkg-a", "pkg-b"], sorted(transitive_npm.keys()))
    asserts.equals(env, ["pkg_a.js"], _basenames(transitive_npm["pkg-a"][DefaultInfo].files.to_list()))
    asserts.equals(env, ["pkg_b.js"], _basenames(transitive_npm["pkg-b"][DefaultInfo].files.to_list()))
    return analysistest.end(env)

def _wasmjs_transitive_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[WasmJsInfo]

    asserts.equals(env, "wasm_top.klib", info.klib.basename)
    asserts.equals(env, None, info.source_jar)
    asserts.false(env, hasattr(info, "deps"))
    asserts.false(env, hasattr(info, "exported_deps"))
    asserts.equals(env, ["pkg-top"], sorted(info.npm_packages.keys()))
    asserts.equals(
        env,
        ["wasm_leaf_a.klib", "wasm_leaf_b.klib", "wasm_mid_dep.klib", "wasm_mid_exported.klib", "wasm_top.klib"],
        _basenames(info.transitive_klibs.to_list()),
    )
    transitive_npm = dict(info.transitive_npm_packages.to_list())
    asserts.equals(env, ["pkg-a", "pkg-b", "pkg-top"], sorted(transitive_npm.keys()))
    asserts.equals(
        env,
        [
            "extra.txt",
            "pkg_a.js",
            "pkg_b.js",
            "pkg_top.js",
            "wasm_leaf_a-sources.jar",
            "wasm_leaf_a.klib",
            "wasm_leaf_b.klib",
            "wasm_mid_dep.klib",
            "wasm_mid_exported.klib",
            "wasm_top.klib",
        ],
        _basenames(target[DefaultInfo].files.to_list()),
    )
    return analysistest.end(env)

klib_leaf_test = analysistest.make(_klib_leaf_test_impl)
klib_library_test = analysistest.make(_klib_library_test_impl)
klib_transitive_test = analysistest.make(_klib_transitive_test_impl)
klib_exported_to_dep_test = analysistest.make(_klib_exported_to_dep_test_impl)
wasmjs_library_test = analysistest.make(_wasmjs_library_test_impl)
wasmjs_transitive_test = analysistest.make(_wasmjs_transitive_test_impl)

def _fixture_file(name, filename):
    write_file(
        name = name,
        out = filename,
        content = ["fixture"],
        tags = ["manual"],
    )

def imports_test_suite(name):
    """Declares analysis tests covering `klib_import`/`klib_library` and `wasmjs_import`/`wasmjs_library`."""
    _fixture_file("_imports_extra_file", "extra.txt")
    native.filegroup(
        name = "_imports_non_klib_dep",
        srcs = [":_imports_extra_file"],
        tags = ["manual"],
    )

    _fixture_file("_imports_leaf_a_klib", "leaf_a.klib")
    _fixture_file("_imports_leaf_a_sources", "leaf_a-sources.jar")
    _fixture_file("_imports_leaf_b_klib", "leaf_b.klib")
    _fixture_file("_imports_mid_exported_klib", "mid_exported.klib")
    _fixture_file("_imports_mid_dep_klib", "mid_dep.klib")
    _fixture_file("_imports_top_klib", "top.klib")
    _fixture_file("_imports_top_exported_klib", "top_exported.klib")

    klib_import(
        name = "_imports_klib_leaf_a",
        klib = ":_imports_leaf_a_klib",
        source_jar = ":_imports_leaf_a_sources",
        konan_target = "ios_arm64",
        tags = ["manual"],
    )
    klib_import(
        name = "_imports_klib_leaf_b",
        klib = ":_imports_leaf_b_klib",
        konan_target = "ios_arm64",
        tags = ["manual"],
    )
    klib_import(
        name = "_imports_klib_mid_exported",
        klib = ":_imports_mid_exported_klib",
        konan_target = "ios_arm64",
        exported_deps = [":_imports_klib_leaf_a"],
        tags = ["manual"],
    )
    klib_import(
        name = "_imports_klib_mid_dep",
        klib = ":_imports_mid_dep_klib",
        konan_target = "ios_arm64",
        deps = [":_imports_klib_leaf_b"],
        tags = ["manual"],
    )
    klib_library(
        name = "_imports_klib_group",
        deps = [":_imports_klib_mid_exported"],
        exported_deps = [":_imports_klib_mid_dep"],
        tags = ["manual"],
    )
    klib_import(
        name = "_imports_klib_top",
        klib = ":_imports_top_klib",
        konan_target = "ios_arm64",
        deps = [":_imports_klib_group", ":_imports_non_klib_dep"],
        exported_deps = [":_imports_klib_leaf_a"],
        tags = ["manual"],
    )
    klib_import(
        name = "_imports_klib_top_exported",
        klib = ":_imports_top_exported_klib",
        konan_target = "ios_arm64",
        exported_deps = [":_imports_klib_mid_dep"],
        tags = ["manual"],
    )

    _fixture_file("_imports_wasm_leaf_a_klib", "wasm_leaf_a.klib")
    _fixture_file("_imports_wasm_leaf_a_sources", "wasm_leaf_a-sources.jar")
    _fixture_file("_imports_wasm_leaf_b_klib", "wasm_leaf_b.klib")
    _fixture_file("_imports_wasm_mid_exported_klib", "wasm_mid_exported.klib")
    _fixture_file("_imports_wasm_mid_dep_klib", "wasm_mid_dep.klib")
    _fixture_file("_imports_wasm_top_klib", "wasm_top.klib")
    _fixture_file("_imports_npm_pkg_a", "pkg_a.js")
    _fixture_file("_imports_npm_pkg_b", "pkg_b.js")
    _fixture_file("_imports_npm_pkg_top", "pkg_top.js")

    wasmjs_import(
        name = "_imports_wasm_leaf_a",
        klib = ":_imports_wasm_leaf_a_klib",
        source_jar = ":_imports_wasm_leaf_a_sources",
        npm_packages = {"pkg-a": ":_imports_npm_pkg_a"},
        tags = ["manual"],
    )
    wasmjs_import(
        name = "_imports_wasm_leaf_b",
        klib = ":_imports_wasm_leaf_b_klib",
        npm_packages = {"pkg-b": ":_imports_npm_pkg_b"},
        tags = ["manual"],
    )
    wasmjs_import(
        name = "_imports_wasm_mid_exported",
        klib = ":_imports_wasm_mid_exported_klib",
        exported_deps = [":_imports_wasm_leaf_a"],
        tags = ["manual"],
    )
    wasmjs_import(
        name = "_imports_wasm_mid_dep",
        klib = ":_imports_wasm_mid_dep_klib",
        deps = [":_imports_wasm_leaf_b"],
        tags = ["manual"],
    )
    wasmjs_library(
        name = "_imports_wasm_group",
        deps = [":_imports_wasm_mid_exported"],
        exported_deps = [":_imports_wasm_mid_dep"],
        tags = ["manual"],
    )
    wasmjs_import(
        name = "_imports_wasm_top",
        klib = ":_imports_wasm_top_klib",
        deps = [":_imports_wasm_group", ":_imports_non_klib_dep"],
        exported_deps = [":_imports_wasm_leaf_a"],
        npm_packages = {"pkg-top": ":_imports_npm_pkg_top"},
        tags = ["manual"],
    )

    klib_leaf_test(
        name = name + "_klib_leaf",
        size = "small",
        target_under_test = ":_imports_klib_leaf_a",
    )
    klib_library_test(
        name = name + "_klib_library",
        size = "small",
        target_under_test = ":_imports_klib_group",
    )
    klib_transitive_test(
        name = name + "_klib_transitive",
        size = "small",
        target_under_test = ":_imports_klib_top",
    )
    klib_exported_to_dep_test(
        name = name + "_klib_exported_to_dep",
        size = "small",
        target_under_test = ":_imports_klib_top_exported",
    )
    wasmjs_library_test(
        name = name + "_wasmjs_library",
        size = "small",
        target_under_test = ":_imports_wasm_group",
    )
    wasmjs_transitive_test(
        name = name + "_wasmjs_transitive",
        size = "small",
        target_under_test = ":_imports_wasm_top",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_klib_leaf",
            ":" + name + "_klib_library",
            ":" + name + "_klib_transitive",
            ":" + name + "_klib_exported_to_dep",
            ":" + name + "_wasmjs_library",
            ":" + name + "_wasmjs_transitive",
        ],
    )
