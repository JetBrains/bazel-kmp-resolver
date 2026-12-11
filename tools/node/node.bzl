"""The Node.js toolchain: the hermetic Node.js distribution of the platform the tests run on."""

NODE_TOOLCHAIN_TYPE = "//tools/node:toolchain_type"

def _node_toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(
        files = ctx.files.files,
        node = ctx.file.node,
        npm_cli_js = ctx.file.npm_cli_js,
    )]

node_toolchain = rule(
    implementation = _node_toolchain_impl,
    attrs = {
        "files": attr.label(allow_files = True, mandatory = True, doc = "The whole distribution: npm-cli.js needs the rest of the npm package at runtime."),
        "node": attr.label(allow_single_file = True, mandatory = True, doc = "The node executable."),
        "npm_cli_js": attr.label(allow_single_file = True, mandatory = True, doc = "npm-cli.js, the entry point of npm."),
    },
    doc = "A Node.js distribution, to be registered with `toolchain` for the platform it runs on.",
)

def _node_file_impl(ctx):
    toolchain = ctx.toolchains[NODE_TOOLCHAIN_TYPE]
    file = getattr(toolchain, ctx.attr.file)
    return [DefaultInfo(files = depset([file]), runfiles = ctx.runfiles(files = toolchain.files))]

node_file = rule(
    implementation = _node_file_impl,
    attrs = {
        "file": attr.string(mandatory = True, values = ["node", "npm_cli_js"], doc = "The file of the toolchain to provide."),
    },
    toolchains = [NODE_TOOLCHAIN_TYPE],
    doc = "Provides one file of the resolved Node.js toolchain for `$(rlocationpath)`, with the whole distribution as runfiles.",
)
