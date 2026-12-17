"""The `kotlin_dependencies` module extension: Kotlin Multiplatform Maven dependencies as Bazel targets.

Each install is resolved by the bazel-kmp-resolver once and stored as a fact in MODULE.bazel.lock; later evaluations, on
any host, build the repositories from the fact without downloading or running the resolver.
"""

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_file")
load("@bazel_tools//tools/build_defs/repo:utils.bzl", "read_netrc", "read_user_netrc")
load("//private:hub.bzl", "hub_contents", "hub_repository")
load(
    "//private:install.bzl",
    "HOSTS",
    "fact_key",
    "fact_value",
    "host",
    "merge_installs",
    "merge_overrides",
    "repository_credentials",
    "resolver_arguments",
    "resolver_source",
    "resolver_tag_errors",
    "root_module_direct_deps",
)

_install = tag_class(
    doc = "Resolves Maven coordinates for platforms into the hub `name`. Tags with the same name are merged.",
    attrs = {
        "coordinates": attr.string_list(doc = "`group:artifact:version` of the libraries, `bom:group:artifact:version` for a Maven BOM, or versionless `group:artifact` when a BOM in the same hub supplies the version; without classifier or packaging."),
        "fetch_sources": attr.bool(doc = "Whether to download the source jars of the JVM and Android libraries as `srcjar`."),
        "name": attr.string(default = "kotlin_deps", doc = "The name of the hub repository."),
        "platforms": attr.string_list(doc = "`jvm`, `android` or Kotlin/Native targets (`ios_arm64`). A tag with coordinates adds `jvm` if empty."),
        "repositories": attr.string_list(doc = "Maven repositories in order. If no tag for this hub sets them, use Maven Central followed by Google Maven for Android, or Maven Central alone otherwise."),
        "substitutions": attr.string_dict(doc = "`group:artifact` to the `group:artifact:version` resolved instead."),
    },
)

_override = tag_class(
    doc = "Redirects a resolved library to a Bazel target. The original remains available with the prefix `original_`.",
    attrs = {
        "coordinates": attr.string(mandatory = True, doc = "Versionless `group:artifact` of the resolved library."),
        "name": attr.string(default = "kotlin_deps", doc = "The name of the hub repository."),
        "platforms": attr.string_list(doc = "Platforms to override. Empty means all platforms of the install."),
        "target": attr.label(mandatory = True, doc = "Replacement target, resolved in the declaring module."),
    },
)

_resolver = tag_class(
    doc = "The resolver binary to run, root module only. A host without a URL gets the pinned release.",
    attrs = {
        "sha256": attr.string_dict(doc = "Host to the sha256 of its binary, required for an https URL."),
        "urls": attr.string_dict(doc = "Host ({}) to an https:// or file:// URL.".format(", ".join(HOSTS))),
    },
)

def _resolver_tag(module_ctx):
    """Returns the validated `resolver` tag of the root module, or None if unset.

    Tags from non-root modules are ignored because resolver binary selection is a root-only setting.

    Args:
      module_ctx: Module extension context (`module_ctx`).

    Returns:
      The root module's `resolver` tag object (with `urls` and `sha256` dicts), or None.
    """
    tags = [tag for module in module_ctx.modules if module.is_root for tag in module.tags.resolver]
    if len(tags) > 1:
        fail("`kotlin_dependencies.resolver` can only be used once.")
    errors = resolver_tag_errors(tags[0]) if tags else []
    if errors:
        fail("Invalid `kotlin_dependencies.resolver`: {}.".format("; ".join(errors)))
    return tags[0] if tags else None

def _download_resolver(module_ctx, resolver_tag):
    """Downloads the resolver binary for the current host; only called on a lockfile fact miss.

    Args:
      module_ctx: Module extension context (`module_ctx`).
      resolver_tag: The root module's `resolver` tag (with `urls` and `sha256` dicts), or None.

    Returns:
      A `path` to the downloaded executable resolver binary.
    """
    resolver_host = host(module_ctx.os.name, module_ctx.os.arch)
    source = resolver_source(resolver_host, module_ctx.getenv("KOTLIN_DEPENDENCIES_RESOLVER_URL"), resolver_tag)
    output = "resolver/bazel-kmp-resolver{}".format(".exe" if resolver_host.startswith("windows") else "")
    module_ctx.download(url = source.url, output = output, executable = True, sha256 = source.sha256)
    return module_ctx.path(output)

def _resolve(module_ctx, resolver, install):
    """Runs the resolver binary for one merged install and encodes its manifest as a lockfile fact.

    Args:
      module_ctx: Module extension context (`module_ctx`).
      resolver: `path` to the resolver executable.
      install: Merged install `struct(name, coordinates, platforms, repositories, substitutions, fetch_sources)`.

    Returns:
      Fact value `dict[library_id -> compact library JSON string]`, see `fact_value()`.
    """
    manifest = module_ctx.path("manifests/{}.json".format(install.name))
    netrc_path = module_ctx.getenv("NETRC")
    netrc = read_netrc(module_ctx, netrc_path) if netrc_path else read_user_netrc(module_ctx)
    credentials = repository_credentials(install.repositories, netrc)
    credentials_file = None
    if credentials:
        # In the working directory of the extension, which Bazel deletes; never in a fact.
        credentials_file = module_ctx.path("credentials/{}.json".format(install.name))
        module_ctx.file(credentials_file, json.encode(credentials))

    # The cache only speeds up the resolutions of this evaluation, it is deleted with the working directory.
    arguments = resolver_arguments(install, module_ctx.path("cache"), manifest, credentials_file)
    module_ctx.report_progress("Resolving the Kotlin dependencies of @{}".format(install.name))
    result = module_ctx.execute([resolver] + arguments, timeout = 3600)
    if result.return_code != 0:
        fail("Resolving @{} failed with exit code {}:\n{}{}".format(install.name, result.return_code, result.stdout, result.stderr))
    return fact_value(json.decode(module_ctx.read(manifest)))

def _kotlin_dependencies_impl(module_ctx):
    """Resolves each merged install (reusing lockfile facts on hit) and declares artifact and hub repos.

    Args:
      module_ctx: Module extension context (`module_ctx`).

    Returns:
      `module_ctx.extension_metadata` recording the active facts and root module direct deps.
    """
    tags = [tag for module in module_ctx.modules for tag in module.tags.install]
    installs = merge_installs(tags)
    overrides = merge_overrides(installs, module_ctx.modules)
    root_deps, root_dev_deps = root_module_direct_deps([
        struct(name = tag.name, dev = module_ctx.is_dev_dependency(tag))
        for module in module_ctx.modules
        if module.is_root
        for tag in module.tags.install
    ])
    resolver_tag = _resolver_tag(module_ctx)

    # Read on every evaluation, so that setting it re-evaluates the extension.
    refresh = module_ctx.getenv("KOTLIN_DEPENDENCIES_REFRESH") == "1"
    resolver = None
    facts = {}
    libraries = {}
    for name, install in installs.items():
        key = fact_key(install)
        value = facts.get(key)
        if value == None and not refresh:
            value = module_ctx.facts.get(key)
        if value == None:
            # The resolver is only downloaded on a fact miss, so a build from a complete lockfile never runs it.
            resolver = resolver or _download_resolver(module_ctx, resolver_tag)
            value = _resolve(module_ctx, resolver, install)

        # Only the facts of the current installs are returned, which prunes the stale ones from the lockfile.
        facts[key] = value
        libraries[name] = value

    contents = hub_contents(installs, libraries, overrides)
    for name, attrs in contents.artifacts.items():
        http_file(name = name, **attrs)
    for name, files in contents.hubs.items():
        hub_repository(name = name, files = files)

    return module_ctx.extension_metadata(
        reproducible = True,
        facts = facts,
        root_module_direct_deps = root_deps,
        root_module_direct_dev_deps = root_dev_deps,
    )

kotlin_dependencies = module_extension(
    implementation = _kotlin_dependencies_impl,
    tag_classes = {"install": _install, "override": _override, "resolver": _resolver},
    # Bump when the fact value changes incompatibly: Bazel then drops the facts and every install is resolved again.
    facts_version = 1,
    doc = "Resolves Kotlin Multiplatform dependencies into one hub repository per install, see README.md.",
)
