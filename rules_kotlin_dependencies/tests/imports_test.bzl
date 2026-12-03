"""Analysis tests of the default klib and WasmJS import rules."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//rules/imports:klib.bzl", "KlibInfo", "klib_import", "klib_library")
load("//rules/imports:wasmjs.bzl", "NpmInfo", "wasmjs_import", "wasmjs_library")

def _basenames(files):
    return sorted([file.basename for file in files])

def _klib_leaf_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[KlibInfo]

    asserts.equals(env, ["leaf_a.klib"], _basenames(info.klibs))
    asserts.equals(env, ["leaf_a-sources.jar"], _basenames(info.source_jars))
    asserts.equals(env, "ios_arm64", info.target)
    asserts.false(env, hasattr(info, "konan_target"))
    asserts.false(env, hasattr(info, "deps"))
    asserts.false(env, hasattr(info, "exported_deps"))
    asserts.false(env, NpmInfo in target)
    asserts.equals(env, ["leaf_a.klib"], _basenames(info.transitive_klibs.to_list()))
    asserts.equals(env, ["leaf_a-sources.jar"], _basenames(info.transitive_source_jars.to_list()))
    asserts.equals(
        env,
        ["leaf_a-sources.jar"],
        _basenames(target[OutputGroupInfo]._source_jars.to_list()),
    )
    asserts.equals(
        env,
        ["leaf_a.klib"],
        _basenames(target[DefaultInfo].files.to_list()),
    )
    return analysistest.end(env)

def _klib_library_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[KlibInfo]

    asserts.equals(env, [], info.klibs)
    asserts.equals(env, [], info.source_jars)
    asserts.equals(env, "ios_arm64", info.target)
    asserts.equals(
        env,
        ["leaf_a.klib", "leaf_b.klib", "mid_a.klib", "mid_b.klib"],
        _basenames(info.transitive_klibs.to_list()),
    )
    asserts.equals(
        env,
        ["leaf_a-sources.jar"],
        _basenames(info.transitive_source_jars.to_list()),
    )
    asserts.equals(
        env,
        ["leaf_a-sources.jar"],
        _basenames(target[OutputGroupInfo]._source_jars.to_list()),
    )
    asserts.equals(
        env,
        ["leaf_a.klib", "leaf_b.klib", "mid_a.klib", "mid_b.klib"],
        _basenames(target[DefaultInfo].files.to_list()),
    )
    return analysistest.end(env)

def _klib_empty_library_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[KlibInfo]

    asserts.equals(env, [], info.klibs)
    asserts.equals(env, [], info.source_jars)
    asserts.equals(env, None, info.target)
    asserts.equals(env, [], info.transitive_klibs.to_list())
    asserts.equals(env, [], info.transitive_source_jars.to_list())
    asserts.equals(env, [], target[DefaultInfo].files.to_list())
    return analysistest.end(env)

def _klib_transitive_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[KlibInfo]

    asserts.equals(env, ["top.klib"], _basenames(info.klibs))
    asserts.equals(env, [], info.source_jars)
    asserts.equals(env, "ios_arm64", info.target)
    asserts.equals(
        env,
        ["leaf_a.klib", "leaf_b.klib", "mid_a.klib", "mid_b.klib", "top.klib"],
        _basenames(info.transitive_klibs.to_list()),
    )
    asserts.equals(
        env,
        ["leaf_a-sources.jar"],
        _basenames(info.transitive_source_jars.to_list()),
    )
    asserts.equals(
        env,
        ["leaf_a-sources.jar"],
        _basenames(target[OutputGroupInfo]._source_jars.to_list()),
    )
    asserts.equals(
        env,
        ["leaf_a.klib", "leaf_b.klib", "mid_a.klib", "mid_b.klib", "top.klib"],
        _basenames(target[DefaultInfo].files.to_list()),
    )
    return analysistest.end(env)

def _klib_target_mismatch_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "target mismatch")
    return analysistest.end(env)

def _klib_wrong_provider_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "does not have mandatory providers: 'KlibInfo'")
    return analysistest.end(env)

def _wasmjs_leaf_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    klib_info = target[KlibInfo]
    npm_info = target[NpmInfo]

    asserts.equals(env, ["wasm_leaf_a.klib"], _basenames(klib_info.klibs))
    asserts.equals(env, ["wasm_leaf_a-sources.jar"], _basenames(klib_info.source_jars))
    asserts.equals(env, "wasmjs", klib_info.target)
    asserts.false(env, hasattr(klib_info, "npm_packages"))
    asserts.equals(env, ["pkg-a"], sorted(npm_info.npm_packages.keys()))
    asserts.equals(env, ["wasm_leaf_a.klib"], _basenames(klib_info.transitive_klibs.to_list()))
    asserts.equals(env, ["wasm_leaf_a-sources.jar"], _basenames(klib_info.transitive_source_jars.to_list()))
    asserts.equals(
        env,
        ["wasm_leaf_a-sources.jar"],
        _basenames(target[OutputGroupInfo]._source_jars.to_list()),
    )
    transitive_npm = dict(npm_info.transitive_npm_packages.to_list())
    asserts.equals(env, ["pkg-a"], sorted(transitive_npm.keys()))
    asserts.equals(
        env,
        ["pkg_a.js", "wasm_leaf_a.klib"],
        _basenames(target[DefaultInfo].files.to_list()),
    )
    return analysistest.end(env)

def _wasmjs_library_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    klib_info = target[KlibInfo]
    npm_info = target[NpmInfo]

    asserts.equals(env, [], klib_info.klibs)
    asserts.equals(env, [], klib_info.source_jars)
    asserts.equals(env, "wasmjs", klib_info.target)
    asserts.equals(env, {}, npm_info.npm_packages)
    asserts.equals(
        env,
        ["wasm_leaf_a.klib", "wasm_leaf_b.klib", "wasm_mid_a.klib", "wasm_mid_b.klib"],
        _basenames(klib_info.transitive_klibs.to_list()),
    )
    asserts.equals(
        env,
        ["wasm_leaf_a-sources.jar"],
        _basenames(klib_info.transitive_source_jars.to_list()),
    )
    asserts.equals(
        env,
        ["wasm_leaf_a-sources.jar"],
        _basenames(target[OutputGroupInfo]._source_jars.to_list()),
    )
    transitive_npm = dict(npm_info.transitive_npm_packages.to_list())
    asserts.equals(env, ["pkg-a", "pkg-b"], sorted(transitive_npm.keys()))
    asserts.equals(env, ["pkg_a.js"], _basenames(transitive_npm["pkg-a"][DefaultInfo].files.to_list()))
    asserts.equals(env, ["pkg_b.js"], _basenames(transitive_npm["pkg-b"][DefaultInfo].files.to_list()))
    return analysistest.end(env)

def _wasmjs_empty_library_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    klib_info = target[KlibInfo]
    npm_info = target[NpmInfo]

    asserts.equals(env, [], klib_info.klibs)
    asserts.equals(env, [], klib_info.source_jars)
    asserts.equals(env, "wasmjs", klib_info.target)
    asserts.equals(env, [], klib_info.transitive_klibs.to_list())
    asserts.equals(env, [], klib_info.transitive_source_jars.to_list())
    asserts.equals(env, {}, npm_info.npm_packages)
    asserts.equals(env, [], npm_info.transitive_npm_packages.to_list())
    asserts.equals(env, [], target[DefaultInfo].files.to_list())
    return analysistest.end(env)

def _wasmjs_transitive_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    klib_info = target[KlibInfo]
    npm_info = target[NpmInfo]

    asserts.equals(env, ["wasm_top.klib"], _basenames(klib_info.klibs))
    asserts.equals(env, [], klib_info.source_jars)
    asserts.equals(env, "wasmjs", klib_info.target)
    asserts.equals(env, ["pkg-top"], sorted(npm_info.npm_packages.keys()))
    asserts.equals(
        env,
        ["wasm_leaf_a.klib", "wasm_leaf_b.klib", "wasm_mid_a.klib", "wasm_mid_b.klib", "wasm_top.klib"],
        _basenames(klib_info.transitive_klibs.to_list()),
    )
    asserts.equals(
        env,
        ["wasm_leaf_a-sources.jar"],
        _basenames(klib_info.transitive_source_jars.to_list()),
    )
    asserts.equals(
        env,
        ["wasm_leaf_a-sources.jar"],
        _basenames(target[OutputGroupInfo]._source_jars.to_list()),
    )
    transitive_npm = dict(npm_info.transitive_npm_packages.to_list())
    asserts.equals(env, ["pkg-a", "pkg-b", "pkg-top"], sorted(transitive_npm.keys()))
    asserts.equals(
        env,
        [
            "pkg_a.js",
            "pkg_b.js",
            "pkg_top.js",
            "wasm_leaf_a.klib",
            "wasm_leaf_b.klib",
            "wasm_mid_a.klib",
            "wasm_mid_b.klib",
            "wasm_top.klib",
        ],
        _basenames(target[DefaultInfo].files.to_list()),
    )
    return analysistest.end(env)

def _wasmjs_wrong_provider_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "does not have mandatory providers:")
    return analysistest.end(env)

def _wasmjs_missing_npm_provider_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "does not have mandatory providers: 'NpmInfo'")
    return analysistest.end(env)

klib_leaf_test = analysistest.make(_klib_leaf_test_impl)
klib_library_test = analysistest.make(_klib_library_test_impl)
klib_empty_library_test = analysistest.make(_klib_empty_library_test_impl)
klib_transitive_test = analysistest.make(_klib_transitive_test_impl)
klib_target_mismatch_test = analysistest.make(_klib_target_mismatch_test_impl, expect_failure = True)
klib_wrong_provider_test = analysistest.make(_klib_wrong_provider_test_impl, expect_failure = True)
wasmjs_leaf_test = analysistest.make(_wasmjs_leaf_test_impl)
wasmjs_library_test = analysistest.make(_wasmjs_library_test_impl)
wasmjs_empty_library_test = analysistest.make(_wasmjs_empty_library_test_impl)
wasmjs_transitive_test = analysistest.make(_wasmjs_transitive_test_impl)
wasmjs_wrong_provider_test = analysistest.make(_wasmjs_wrong_provider_test_impl, expect_failure = True)
wasmjs_missing_npm_provider_test = analysistest.make(_wasmjs_missing_npm_provider_test_impl, expect_failure = True)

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
    _fixture_file("_imports_mid_a_klib", "mid_a.klib")
    _fixture_file("_imports_mid_b_klib", "mid_b.klib")
    _fixture_file("_imports_top_klib", "top.klib")
    _fixture_file("_imports_macos_klib", "macos.klib")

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
        name = "_imports_klib_mid_a",
        klib = ":_imports_mid_a_klib",
        konan_target = "ios_arm64",
        deps = [":_imports_klib_leaf_a"],
        tags = ["manual"],
    )
    klib_import(
        name = "_imports_klib_mid_b",
        klib = ":_imports_mid_b_klib",
        konan_target = "ios_arm64",
        deps = [":_imports_klib_leaf_b"],
        tags = ["manual"],
    )
    klib_library(
        name = "_imports_klib_empty_group",
        tags = ["manual"],
    )
    klib_library(
        name = "_imports_klib_group",
        deps = [":_imports_klib_mid_a", ":_imports_klib_mid_b", ":_imports_klib_empty_group"],
        tags = ["manual"],
    )
    klib_import(
        name = "_imports_klib_top",
        klib = ":_imports_top_klib",
        konan_target = "ios_arm64",
        deps = [":_imports_klib_group", ":_imports_klib_leaf_a"],
        tags = ["manual"],
    )
    klib_import(
        name = "_imports_klib_macos",
        klib = ":_imports_macos_klib",
        konan_target = "macos_arm64",
        tags = ["manual"],
    )
    klib_import(
        name = "_imports_klib_mismatch_import",
        klib = ":_imports_macos_klib",
        konan_target = "macos_arm64",
        deps = [":_imports_klib_group"],
        tags = ["manual"],
    )
    klib_library(
        name = "_imports_klib_mismatch_library",
        deps = [":_imports_klib_leaf_a", ":_imports_klib_macos"],
        tags = ["manual"],
    )
    klib_import(
        name = "_imports_klib_wrong_provider",
        klib = ":_imports_top_klib",
        konan_target = "ios_arm64",
        deps = [":_imports_non_klib_dep"],
        tags = ["manual"],
    )

    _fixture_file("_imports_wasm_leaf_a_klib", "wasm_leaf_a.klib")
    _fixture_file("_imports_wasm_leaf_a_sources", "wasm_leaf_a-sources.jar")
    _fixture_file("_imports_wasm_leaf_b_klib", "wasm_leaf_b.klib")
    _fixture_file("_imports_wasm_mid_a_klib", "wasm_mid_a.klib")
    _fixture_file("_imports_wasm_mid_b_klib", "wasm_mid_b.klib")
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
        name = "_imports_wasm_mid_a",
        klib = ":_imports_wasm_mid_a_klib",
        deps = [":_imports_wasm_leaf_a"],
        tags = ["manual"],
    )
    wasmjs_import(
        name = "_imports_wasm_mid_b",
        klib = ":_imports_wasm_mid_b_klib",
        deps = [":_imports_wasm_leaf_b"],
        tags = ["manual"],
    )
    wasmjs_library(
        name = "_imports_wasm_empty_group",
        tags = ["manual"],
    )
    wasmjs_library(
        name = "_imports_wasm_group",
        deps = [":_imports_wasm_mid_a", ":_imports_wasm_mid_b", ":_imports_wasm_empty_group"],
        tags = ["manual"],
    )
    wasmjs_import(
        name = "_imports_wasm_top",
        klib = ":_imports_wasm_top_klib",
        deps = [":_imports_wasm_group", ":_imports_wasm_leaf_a"],
        npm_packages = {"pkg-top": ":_imports_npm_pkg_top"},
        tags = ["manual"],
    )
    wasmjs_import(
        name = "_imports_wasm_wrong_provider",
        klib = ":_imports_wasm_top_klib",
        deps = [":_imports_non_klib_dep"],
        tags = ["manual"],
    )
    wasmjs_import(
        name = "_imports_wasm_native_dep",
        klib = ":_imports_wasm_top_klib",
        deps = [":_imports_klib_leaf_a"],
        tags = ["manual"],
    )
    klib_import(
        name = "_imports_klib_wasm_dep",
        klib = ":_imports_top_klib",
        konan_target = "ios_arm64",
        deps = [":_imports_wasm_leaf_a"],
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
    klib_empty_library_test(
        name = name + "_klib_empty_library",
        size = "small",
        target_under_test = ":_imports_klib_empty_group",
    )
    klib_transitive_test(
        name = name + "_klib_transitive",
        size = "small",
        target_under_test = ":_imports_klib_top",
    )
    klib_target_mismatch_test(
        name = name + "_klib_target_mismatch_import",
        size = "small",
        target_under_test = ":_imports_klib_mismatch_import",
    )
    klib_target_mismatch_test(
        name = name + "_klib_target_mismatch_library",
        size = "small",
        target_under_test = ":_imports_klib_mismatch_library",
    )
    klib_target_mismatch_test(
        name = name + "_klib_wasm_dep_rejected",
        size = "small",
        target_under_test = ":_imports_klib_wasm_dep",
    )
    klib_wrong_provider_test(
        name = name + "_klib_wrong_provider",
        size = "small",
        target_under_test = ":_imports_klib_wrong_provider",
    )
    wasmjs_leaf_test(
        name = name + "_wasmjs_leaf",
        size = "small",
        target_under_test = ":_imports_wasm_leaf_a",
    )
    wasmjs_library_test(
        name = name + "_wasmjs_library",
        size = "small",
        target_under_test = ":_imports_wasm_group",
    )
    wasmjs_empty_library_test(
        name = name + "_wasmjs_empty_library",
        size = "small",
        target_under_test = ":_imports_wasm_empty_group",
    )
    wasmjs_transitive_test(
        name = name + "_wasmjs_transitive",
        size = "small",
        target_under_test = ":_imports_wasm_top",
    )
    wasmjs_wrong_provider_test(
        name = name + "_wasmjs_wrong_provider",
        size = "small",
        target_under_test = ":_imports_wasm_wrong_provider",
    )
    wasmjs_missing_npm_provider_test(
        name = name + "_wasmjs_native_dep_rejected",
        size = "small",
        target_under_test = ":_imports_wasm_native_dep",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_klib_leaf",
            ":" + name + "_klib_library",
            ":" + name + "_klib_empty_library",
            ":" + name + "_klib_transitive",
            ":" + name + "_klib_target_mismatch_import",
            ":" + name + "_klib_target_mismatch_library",
            ":" + name + "_klib_wasm_dep_rejected",
            ":" + name + "_klib_wrong_provider",
            ":" + name + "_wasmjs_leaf",
            ":" + name + "_wasmjs_library",
            ":" + name + "_wasmjs_empty_library",
            ":" + name + "_wasmjs_transitive",
            ":" + name + "_wasmjs_wrong_provider",
            ":" + name + "_wasmjs_native_dep_rejected",
        ],
    )
