"""Macros declaring Bazel-in-Bazel integration tests for the consumer workspaces under e2e/."""

load("@bazel_binaries//:defs.bzl", "bazel_binaries")
load(
    "@rules_bazel_integration_test//bazel_integration_test:defs.bzl",
    "bazel_integration_test",
    "integration_test_utils",
)

def e2e_integration_test(
        name,
        workspace,
        refresh_with_native_image = False,
        test_runner = "//tools/e2e:BazelIntegrationTestRunner"):
    """Declares a manual bazel_integration_test for a consumer workspace under e2e/.

    Args:
      name: Name of the test target (`bazel test //e2e:<name>`).
      workspace: Subdirectory under `e2e/` containing the consumer MODULE.bazel.
      refresh_with_native_image: If True, build `//resolver:native_image` and re-resolve with
        `KOTLIN_DEPENDENCIES_REFRESH=1` to verify the checked-in lockfile facts reproduce identically.
      test_runner: Label of the `bazel_integration_test` runner target invoked against the workspace.
    """
    workspace_files = native.glob(
        ["{}/**".format(workspace)],
        exclude = [
            "{}/bazel-*".format(workspace),
            "{}/bazel-*/**".format(workspace),
            "{}/user.bazelrc".format(workspace),
        ],
    )
    data = [
        "//:module_files",
        "//tools:downloader.cfg",
    ]
    env = {
        "E2E_DOWNLOADER_CFG": "$(rlocationpath //tools:downloader.cfg)",
        "E2E_MODULE_FILES": "$(rlocationpaths //:module_files)",
        "E2E_WORKSPACE_NAME": workspace,
    }
    if refresh_with_native_image:
        data.append("//resolver:native_image")
        env["E2E_RESOLVER_BINARY"] = "$(rlocationpath //resolver:native_image)"

    tags = list(integration_test_utils.DEFAULT_INTEGRATION_TEST_TAGS)
    for tag in ["manual", "no-sandbox", "requires-network"]:
        if tag not in tags:
            tags.append(tag)

    # Suffix `_test` so the generated sh_test executable does not collide with the `e2e/<workspace>/` directory in runfiles.
    test_name = "{}_test".format(name)
    bazel_integration_test(
        name = test_name,
        additional_env_inherit = [
            "ANDROID_HOME",
            "ANDROID_SDK_ROOT",
            "ANDROID_NDK_HOME",
            "RULES_KOTLIN_DEPENDENCIES_REPOSITORY_CACHE",
        ],
        bazel_binaries = bazel_binaries,
        bazel_version = bazel_binaries.versions.current,
        data = data,
        env = env,
        tags = tags,
        test_runner = test_runner,
        timeout = "long",
        workspace_files = workspace_files,
        workspace_path = workspace,
    )

    native.test_suite(
        name = name,
        tags = ["manual"],
        tests = [":{}".format(test_name)],
    )
