"""Analysis test verifying Android provider forwarding across inlined redirects."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_android//providers:providers.bzl", "AndroidNativeLibsInfo", "StarlarkAndroidResourcesInfo")
load("@rules_java//java/common:java_info.bzl", "JavaInfo")

def _check_redirect_test_impl(ctx):
    """Verifies that an Android consumer inherits AAR resources/native libs and keeps private JARs off compile classpath.

    Args:
      ctx: Analysis test rule context (`ctx`) with `target_under_test`, `aar`, and `private_jar` attrs.

    Returns:
      `analysistest.end(env)` provider list.
    """
    env = analysistest.begin(ctx)
    aar = ctx.attr.aar
    consumer = analysistest.target_under_test(env)
    for provider, field in [
        (StarlarkAndroidResourcesInfo, "transitive_manifests"),
        (StarlarkAndroidResourcesInfo, "transitive_compiled_resources"),
        (AndroidNativeLibsInfo, "native_libs"),
    ]:
        expected = getattr(aar[provider], field).to_list()
        actual = getattr(consumer[provider], field).to_list()
        asserts.true(
            env,
            bool(expected) and all([file in actual for file in expected]),
            "Missing {} from {}".format(field, aar.label),
        )

    java = consumer[JavaInfo]
    compile_jars = java.compile_jars.to_list()
    for jar in aar[JavaInfo].compile_jars.to_list():
        asserts.true(env, jar in compile_jars, "Missing exported dependency: {}".format(jar))

    private = ctx.attr.private_jar[JavaInfo]
    asserts.true(
        env,
        bool(private.compile_jars.to_list()) and bool(private.runtime_output_jars),
        "Expected a private JAR on the Compose dependency graph",
    )
    for jar in private.compile_jars.to_list():
        asserts.false(env, jar in compile_jars, "Private dependency exported: {}".format(jar))
    runtime_jars = java.transitive_runtime_jars.to_list()
    for jar in private.runtime_output_jars:
        asserts.true(env, jar in runtime_jars, "Missing runtime dependency: {}".format(jar))

    return analysistest.end(env)

check_redirect_test = analysistest.make(
    _check_redirect_test_impl,
    attrs = {
        "aar": attr.label(mandatory = True),
        "private_jar": attr.label(mandatory = True),
    },
)

def _check_jar_to_aar_test_impl(ctx):
    """Verifies that transitive AAR resources and exported AAR jars survive an intermediate Android JAR target.

    Args:
      ctx: Analysis test rule context (`ctx`) with `target_under_test`, `aar`, and `exported_aar` attrs.

    Returns:
      `analysistest.end(env)` provider list.
    """
    env = analysistest.begin(ctx)
    aar = ctx.attr.aar
    exported_aar = ctx.attr.exported_aar
    consumer = analysistest.target_under_test(env)

    # Transitive AAR manifests and compiled resources must survive the intermediate JAR target.
    for field in ["transitive_manifests", "transitive_compiled_resources"]:
        expected = getattr(aar[StarlarkAndroidResourcesInfo], field).to_list()
        actual = getattr(consumer[StarlarkAndroidResourcesInfo], field).to_list()
        asserts.true(
            env,
            bool(expected) and all([file in actual for file in expected]),
            "Missing {} from {}".format(field, aar.label),
        )

    # Both the JAR itself and its exported AAR must stay on the consumer's compile classpath.
    compile_jars = consumer[JavaInfo].compile_jars.to_list()
    for jar in exported_aar[JavaInfo].compile_jars.to_list():
        asserts.true(env, jar in compile_jars, "Missing exported AAR jar: {}".format(jar))
    return analysistest.end(env)

check_jar_to_aar_test = analysistest.make(
    _check_jar_to_aar_test_impl,
    attrs = {
        "aar": attr.label(mandatory = True),
        "exported_aar": attr.label(mandatory = True),
    },
)
