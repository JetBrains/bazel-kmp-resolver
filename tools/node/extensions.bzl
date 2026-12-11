"""Hermetic Node.js distributions, one repository per platform. Only the one of the resolved toolchain is fetched."""

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")

_VERSION = "22.22.2"

# sha256 values from https://nodejs.org/dist/v22.22.2/SHASUMS256.txt
# `name` is the platform suffix of the repository, which //tools/node declares a toolchain for.
_NODE_DISTRIBUTIONS = [
    struct(
        name = "linux_x64",
        archive = "linux-x64.tar.gz",
        sha256 = "978978a635eef872fa68beae09f0aad0bbbae6757e444da80b570964a97e62a3",
        node_path = "bin/node",
        npm_cli_js_path = "lib/node_modules/npm/bin/npm-cli.js",
    ),
    struct(
        name = "linux_arm64",
        archive = "linux-arm64.tar.gz",
        sha256 = "b2f3a96f31486bfc365192ad65ced14833ad2a3c2e1bcefec4846902f264fa28",
        node_path = "bin/node",
        npm_cli_js_path = "lib/node_modules/npm/bin/npm-cli.js",
    ),
    struct(
        name = "macos_x64",
        archive = "darwin-x64.tar.gz",
        sha256 = "12a6abb9c2902cf48a21120da13f87fde1ed1b71a13330712949e8db818708ba",
        node_path = "bin/node",
        npm_cli_js_path = "lib/node_modules/npm/bin/npm-cli.js",
    ),
    struct(
        name = "macos_arm64",
        archive = "darwin-arm64.tar.gz",
        sha256 = "db4b275b83736df67533529a18cc55de2549a8329ace6c7bcc68f8d22d3c9000",
        node_path = "bin/node",
        npm_cli_js_path = "lib/node_modules/npm/bin/npm-cli.js",
    ),
    struct(
        name = "windows_x64",
        archive = "win-x64.zip",
        sha256 = "7c93e9d92bf68c07182b471aa187e35ee6cd08ef0f24ab060dfff605fcc1c57c",
        node_path = "node.exe",
        npm_cli_js_path = "node_modules/npm/bin/npm-cli.js",
    ),
    struct(
        name = "windows_arm64",
        archive = "win-arm64.zip",
        sha256 = "380d375cf650c5a7f2ef3ce29ac6ea9a1c9d2ec8ea8e8391e1a34fd543886ab3",
        node_path = "node.exe",
        npm_cli_js_path = "node_modules/npm/bin/npm-cli.js",
    ),
]

# Only //tools/node uses the distribution. The main repository by its module name, which the repositories of the
# module's own extensions see.
_BUILD = """\
# The whole distribution: npm-cli.js needs the rest of the npm package next to it at runtime.
filegroup(
    name = "dist",
    srcs = glob(["**"], exclude = ["**/* *"]),
    visibility = ["@bazel_kmp_resolver//tools/node:__pkg__"],
)

exports_files(
    ["{node_path}", "{npm_cli_js_path}"],
    visibility = ["@bazel_kmp_resolver//tools/node:__pkg__"],
)
"""

def _node_distributions_impl(module_ctx):
    for d in _NODE_DISTRIBUTIONS:
        http_archive(
            name = "node_{}".format(d.name),
            urls = ["https://nodejs.org/dist/v{v}/node-v{v}-{a}".format(v = _VERSION, a = d.archive)],
            sha256 = d.sha256,
            strip_prefix = "node-v{v}-{a}".format(v = _VERSION, a = d.archive.replace(".tar.gz", "").replace(".zip", "")),
            build_file_content = _BUILD.format(node_path = d.node_path, npm_cli_js_path = d.npm_cli_js_path),
        )
    return module_ctx.extension_metadata(reproducible = True)

node_distributions = module_extension(implementation = _node_distributions_impl)
