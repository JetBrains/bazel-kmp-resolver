"""Unit tests of `rules/naming.bzl`."""

# =============================================================================
# TUTORIAL — tests/naming_test.bzl: HOW Starlark unit tests work
#
# bazel_skylib's `unittest` framework turns a plain Starlark function into
# a Bazel test target — no build actions, no analysis, just Starlark
# evaluated by a test runner script:
#   * each `_..._impl(ctx)` function is one TEST CASE: it calls
#     `unittest.begin(ctx)` to get an `env`, records assertions on it
#     (asserts.equals/true/false/...), and returns `unittest.end(env)`;
#     failed assertions accumulate and fail the target,
#   * `unittest.make(impl)` wraps one impl into a RULE (`x_test = unittest
#     .make(...)` below); tests/BUILD.bazel instantiates the suites, and
#     Bazel runs each case as a test target through the bash/cmd
#     toolchains registered in MODULE.bazel,
#   * `unittest.suite(name, ...tests)` bundles them: one `//tests:naming_
#     test` target reporting per case (the `*_test_suite` convention).
#
# Gradle lens: like JUnit, minus annotations — the wiring is three explicit
# Starlark calls instead of a runner discovering @Test methods.
#
# These tests run against PURE functions (naming.bzl needs no Bazel
# context objects), which is exactly why the rules are factored that way:
# everything decidable without a `module_ctx` lives in a pure, testable
# function. Run: `bazel test //tests/...` from rules_kotlin_dependencies/.
# =============================================================================

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//rules:naming.bzl",
    "artifact_classifier",
    "basename_from_url",
    "build_target_name",
    "maven_coordinate_parts",
    "maven_module_id",
    "repository_name_part",
    "versionless_target_name",
)
load(
    "//rules:repositories.bzl",
    "artifact_repository_name",
    "npm_repository_name",
)

# Locks in: the target-name regime — lowercase, separators collapsed.
def _build_target_name_test_impl(ctx):
    env = unittest.begin(ctx)

    # Lowercase, every non-alphanumeric character replaced by one `_`.
    asserts.equals(
        env,
        "io_ktor_ktor_client_core_jvm_3_6_0",
        build_target_name("io.ktor:ktor-client-core-jvm:3.6.0"),
    )
    asserts.equals(
        env,
        "org_jetbrains_kotlin_kotlin_stdlib",
        build_target_name("org.jetbrains.kotlin:kotlin-stdlib"),
    )

    # Consecutive separators collapse into one `_`, leading and trailing ones are stripped.
    asserts.equals(env, "a_b_c", build_target_name("a..b--c"))

    return unittest.end(env)

# Locks in: versionless alias names — identical for coordinate and module
# id input (that is what makes the aliases consumable either way).
def _versionless_target_name_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        "io_ktor_ktor_client_core",
        versionless_target_name("io.ktor:ktor-client-core:3.6.0"),
    )
    asserts.equals(
        env,
        "io_ktor_ktor_client_core",
        versionless_target_name("io.ktor:ktor-client-core"),
    )

    return unittest.end(env)

# Locks in: module-id extraction accepts both id shapes.
def _maven_module_id_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(env, "io.ktor:ktor-client-core", maven_module_id("io.ktor:ktor-client-core:3.6.0"))
    asserts.equals(env, "io.ktor:ktor-client-core", maven_module_id("io.ktor:ktor-client-core"))

    return unittest.end(env)

# Locks in: coordinate parsing (the shape the install tag validates).
def _maven_coordinate_parts_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        ["io.ktor", "ktor-client-core", "3.6.0"],
        maven_coordinate_parts("io.ktor:ktor-client-core:3.6.0"),
    )

    return unittest.end(env)

# Locks in: the repository-name regime — case kept, dots/dashes to `_`.
def _repository_name_part_test_impl(ctx):
    env = unittest.begin(ctx)

    # Case kept, dots and dashes replaced by `_`.
    asserts.equals(env, "io_ktor", repository_name_part("io.ktor"))
    asserts.equals(env, "AndroidX_annotation", repository_name_part("AndroidX.annotation"))
    asserts.equals(env, "js_joda_time", repository_name_part("js-joda-time"))

    return unittest.end(env)

# The dot between install prefix and artifact portion makes the names
# unambiguous: neither Maven/npm suffixes nor their sanitized parts contain it.
def _install_repository_names_test_impl(ctx):
    env = unittest.begin(ctx)

    artifact = {
        "artifactId": "widget",
        "groupId": "com.example",
        "version": "1.0",
        "urls": ["https://repo.example/com/example/widget/1.0/widget-1.0.jar"],
    }
    package = {"name": "@scope/widget", "version": "1.0"}

    asserts.equals(env, "a-b.com_example_widget_1_0_http", artifact_repository_name("a-b", artifact))
    asserts.equals(env, "a_b.com_example_widget_1_0_http", artifact_repository_name("a_b", artifact))
    asserts.equals(env, "a-b.npm_scope_widget_1_0_http", npm_repository_name("a-b", package))
    asserts.equals(env, "a_b.npm_scope_widget_1_0_http", npm_repository_name("a_b", package))

    # Avoid a cross-boundary collision: install `a_b` + group `c` previously
    # matched install `a` + group `b_c` after both were joined with `_`.
    group_c = {
        "artifactId": artifact["artifactId"],
        "groupId": "c",
        "version": artifact["version"],
        "urls": artifact["urls"],
    }
    group_b_c = {
        "artifactId": artifact["artifactId"],
        "groupId": "b_c",
        "version": artifact["version"],
        "urls": artifact["urls"],
    }
    asserts.equals(env, "a_b.c_widget_1_0_http", artifact_repository_name("a_b", group_c))
    asserts.equals(env, "a.b_c_widget_1_0_http", artifact_repository_name("a", group_b_c))

    return unittest.end(env)

# Locks in: URL basename extraction, query/fragment stripped.
def _basename_from_url_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(env, "lib-jvm-1.0.jar", basename_from_url("https://example.com/maven/lib-jvm-1.0.jar"))
    asserts.equals(env, "lib-jvm-1.0.jar", basename_from_url("https://example.com/maven/lib-jvm-1.0.jar?query=1#fragment"))

    return unittest.end(env)

# Locks in: classifier sniffing, including the samples-sources case the
# source_jar disambiguation and the repository naming rely on.
def _artifact_classifier_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        "",
        artifact_classifier("ktor-client-core-jvm-3.6.0.jar", "ktor-client-core-jvm", "3.6.0"),
    )
    asserts.equals(
        env,
        "sources",
        artifact_classifier("ktor-client-core-jvm-3.6.0-sources.jar", "ktor-client-core-jvm", "3.6.0"),
    )
    asserts.equals(
        env,
        "samples-sources",
        artifact_classifier("ktor-client-core-jvm-3.6.0-samples-sources.jar", "ktor-client-core-jvm", "3.6.0"),
    )

    return unittest.end(env)

build_target_name_test = unittest.make(_build_target_name_test_impl)
versionless_target_name_test = unittest.make(_versionless_target_name_test_impl)
maven_module_id_test = unittest.make(_maven_module_id_test_impl)
maven_coordinate_parts_test = unittest.make(_maven_coordinate_parts_test_impl)
repository_name_part_test = unittest.make(_repository_name_part_test_impl)
install_repository_names_test = unittest.make(_install_repository_names_test_impl)
basename_from_url_test = unittest.make(_basename_from_url_test_impl)
artifact_classifier_test = unittest.make(_artifact_classifier_test_impl)

def naming_test_suite(name):
    unittest.suite(
        name,
        build_target_name_test,
        versionless_target_name_test,
        maven_module_id_test,
        maven_coordinate_parts_test,
        repository_name_part_test,
        install_repository_names_test,
        basename_from_url_test,
        artifact_classifier_test,
    )
