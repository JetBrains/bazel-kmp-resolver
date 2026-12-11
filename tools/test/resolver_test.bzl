"""The JUnit 5 test targets of the resolver."""

load("@contrib_rules_jvm//java:defs.bzl", "java_junit5_test")
load("@rules_kotlin//kotlin:jvm.bzl", "kt_jvm_library")

def resolver_test(name, src = None, data = [], network = False, node = False):
    """One test class as a test target with its own library: `bazel test //:<name>`.

    Args:
      name: the simple name of the test class.
      src: the source file of the test class, `test/org/jetbrains/kmp/resolver/<name>.kt` by default.
      data: the files of `testResources` the test reads through the runfiles (`testResourceFile`).
      network: whether the test resolves against the live Maven repositories or npm.
      node: whether the test runs the hermetic Node.js of `//tools/node`.
    """
    src = src or "test/org/jetbrains/kmp/resolver/{}.kt".format(name)
    kt_jvm_library(
        name = "{}_lib".format(name),
        testonly = True,
        srcs = [src],
        # The tests use `internal` declarations of the main sources and of the test helpers (one Kotlin module).
        associates = [
            ":resolver_lib",
            ":resolver_test_support",
        ],
        plugins = [":serialization_plugin"],
        deps = [
            "@kmp_maven//:org_jetbrains_amper_async_processes",
            "@kmp_maven//:org_jetbrains_amper_dependency_resolution",
            "@kmp_maven//:org_jetbrains_amper_gradle_module_metadata",
            "@kmp_maven//:org_jetbrains_kotlin_kotlin_reflect",
            "@kmp_maven//:org_jetbrains_kotlin_kotlin_test",
            "@kmp_maven//:org_jetbrains_kotlin_kotlin_test_junit5",
            "@kmp_maven//:org_jetbrains_kotlin_kotlin_tooling_core",
            "@kmp_maven//:org_jetbrains_kotlinx_kotlinx_coroutines_core_jvm",
            "@kmp_maven//:org_jetbrains_kotlinx_kotlinx_serialization_core",
            "@kmp_maven//:org_jetbrains_kotlinx_kotlinx_serialization_json",
            "@kmp_maven//:org_junit_jupiter_junit_jupiter_api",
            "@kmp_maven//:org_opentest4j_opentest4j",
        ],
    )
    java_junit5_test(
        name = name,
        # Live resolutions start from an empty cache and depend on the latency of the repositories (the slowest suites
        # take about a minute locally): `medium` leaves 5 minutes instead of the 60 seconds of `small`.
        size = "medium" if network else "small",
        data = data + ([
            "//tools/node",
            "//tools/node:npm_cli_js",
        ] if node else []),
        env = {
            "KMP_RESOLVER_NODE": "$(rlocationpath //tools/node)",
            "KMP_RESOLVER_NPM_CLI_JS": "$(rlocationpath //tools/node:npm_cli_js)",
        } if node else {},
        tags = ["requires-network"] if network else [],
        test_class = src.removeprefix("test/").removesuffix(".kt").replace("/", "."),
        runtime_deps = [
            ":{}_lib".format(name),
            # What java_junit5_test expects the test to bring.
            "@kmp_maven//:org_junit_jupiter_junit_jupiter_engine",
            "@kmp_maven//:org_junit_platform_junit_platform_launcher",
            "@kmp_maven//:org_junit_platform_junit_platform_reporting",
        ],
    )

def check_resolver_tests(test_srcs):
    """Fails unless every test source is the `src` of a `resolver_test`; call it after the last `resolver_test`.

    Args:
      test_srcs: the test sources of the package, `glob(["test/**/*Test.kt"])`.
    """
    declared = [
        src.removeprefix(":")
        for rule in native.existing_rules().values()
        for src in rule.get("srcs", [])
    ]
    missing = [src for src in test_srcs if src not in declared]
    if missing:
        fail("Test sources without a `resolver_test` in BUILD.bazel, they would never run: {}".format(", ".join(missing)))
