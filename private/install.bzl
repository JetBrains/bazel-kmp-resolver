"""Merging the `install` tags and preparing a resolver run: everything of the extension that needs no `module_ctx`."""

load("@bazel_tools//tools/build_defs/repo:utils.bzl", "use_netrc")
load(":resolver_release.bzl", "RESOLVER_SHA256", "RESOLVER_VERSION")

visibility(["//..."])

MAVEN_CENTRAL = "https://repo1.maven.org/maven2"
GOOGLE_MAVEN = "https://dl.google.com/dl/android/maven2"

# The hosts of the `resolver` tag; the releases have a binary for all of them but windows_arm64.
HOSTS = ["linux_arm64", "linux_x64", "macos_arm64", "macos_x64", "windows_arm64", "windows_x64"]

_RELEASE_URL = "https://github.com/JetBrains/bazel-kmp-resolver/releases/download/{version}/bazel-kmp-resolver-{host}{extension}"

_UNSUPPORTED_PLATFORMS = ["js", "wasm_js", "wasmjs"]

def merge_installs(tags):
    """Merges the `install` tags with the same name into one install per hub and checks it.

    A tag with coordinates defaults to `jvm`. Repository defaults apply only when no tag for the hub
    specifies repositories.

    Args:
      tags: List of `install` tag objects in `module_ctx.modules` order, each with `name`,
        `coordinates`, `platforms`, `repositories`, `substitutions`, and `fetch_sources`.

    Returns:
      A `dict[hub_name -> struct(name, coordinates, platforms, repositories, substitutions, fetch_sources)]`
      with sorted `coordinates`/`platforms`/`substitutions` keys and deduplicated `repositories` in
      first-seen order.
    """
    merged = {}
    for tag in tags:
        install = merged.setdefault(tag.name, {
            "coordinates": set(),
            "fetch_sources": False,
            "platforms": set(),
            "repositories": set(),
            "substitutions": {},
        })

        install["coordinates"].update(tag.coordinates)
        install["platforms"].update(tag.platforms or (["jvm"] if tag.coordinates else []))
        install["repositories"].update(tag.repositories)
        for original, substitute in tag.substitutions.items():
            if install["substitutions"].get(original, substitute) != substitute:
                fail("Conflicting substitutions of `{}` in `{}`: `{}` and `{}`.".format(
                    original,
                    tag.name,
                    install["substitutions"][original],
                    substitute,
                ))
            install["substitutions"][original] = substitute
        install["fetch_sources"] = install["fetch_sources"] or tag.fetch_sources

    installs = {
        name: struct(
            name = name,
            coordinates = sorted(install["coordinates"]),
            platforms = sorted(install["platforms"]),
            repositories = list(install["repositories"]) or _default_repositories(install["platforms"]),
            substitutions = {key: install["substitutions"][key] for key in sorted(install["substitutions"])},
            fetch_sources = install["fetch_sources"],
        )
        for name, install in merged.items()
    }
    for name, install in installs.items():
        errors = install_errors(install)
        if errors:
            fail("Invalid `kotlin_dependencies.install` of `{}`: {}.".format(name, "; ".join(errors)))
    return installs

def _default_repositories(platforms):
    """Returns the default Maven repository URLs when no `install` tag for a hub sets `repositories`.

    Args:
      platforms: Collection of platform name strings (e.g. `"jvm"`, `"android"`, `"ios_arm64"`).

    Returns:
      A list of repository URL strings: `[MAVEN_CENTRAL, GOOGLE_MAVEN]` if `"android"` is in
      `platforms`, otherwise `[MAVEN_CENTRAL]`.
    """
    return [MAVEN_CENTRAL, GOOGLE_MAVEN] if "android" in platforms else [MAVEN_CENTRAL]

def merge_overrides(installs, modules):
    """Collects target overrides separately from the inputs to Maven resolution.

    Args:
      installs: Merged installs `dict[hub_name -> install struct]`, see `merge_installs()`.
      modules: List of `bazel_module` objects using the extension, root module first if present.

    Returns:
      A `dict[(hub_name, platform) -> dict[group_artifact -> replacement Label]]` where
      `group_artifact` is a versionless `"group:artifact"` string.
    """
    overrides = {}
    root_overrides = set()
    for module in modules:
        for tag in module.tags.override:
            if tag.name not in installs:
                fail("Unknown hub `{}` in `kotlin_dependencies.override`.".format(tag.name))
            if not _is_id(tag.coordinates, 2):
                fail("Expected `group:artifact` in `kotlin_dependencies.override`, got `{}`.".format(tag.coordinates))
            platforms = installs[tag.name].platforms
            for platform in tag.platforms or platforms:
                if platform not in platforms:
                    fail("Cannot override `{}`: @{} has no platform `{}`.".format(tag.coordinates, tag.name, platform))
                key = (tag.name, platform)
                if not module.is_root and (key, tag.coordinates) in root_overrides:
                    continue
                targets = overrides.setdefault(key, {})
                if targets.get(tag.coordinates, tag.target) != tag.target:
                    fail("Conflicting overrides for `{}` in @{}//{}: {} and {}.".format(tag.coordinates, tag.name, platform, targets[tag.coordinates], tag.target))
                targets[tag.coordinates] = tag.target
                if module.is_root:
                    root_overrides.add((key, tag.coordinates))
    return overrides

def install_errors(install):
    """The problems of a merged install that would otherwise surface as resolver errors.

    Args:
      install: Merged install `struct(name, coordinates, platforms, repositories, substitutions, fetch_sources)`.

    Returns:
      A list of human-readable error strings, empty if `install` is valid.
    """
    errors = [] if install.coordinates else ["no `coordinates` in any tag"]
    has_bom = any([_is_bom(c) for c in install.coordinates])
    for c in install.coordinates:
        if c.startswith("bom:"):
            if not _is_bom(c):
                errors.append("the coordinate `{}` is not `bom:group:artifact:version`".format(c))
        elif not _is_id(c, 3) and not (has_bom and _is_id(c, 2)):
            expected = "`group:artifact:version` or `group:artifact`" if has_bom else "`group:artifact:version`"
            errors.append("the coordinate `{}` is not {}".format(c, expected))
    for original, substitute in install.substitutions.items():
        if not _is_id(original, 2) or not _is_id(substitute, 3):
            errors.append("the substitution `{}` -> `{}` is not `group:artifact` -> `group:artifact:version`".format(original, substitute))
    errors.extend([
        "the platform `{}` is not supported yet: Kotlin/JS and Kotlin/Wasm dependencies are a follow-up".format(platform)
        for platform in install.platforms
        if platform in _UNSUPPORTED_PLATFORMS
    ])
    return errors

def _is_bom(coordinate):
    """Returns whether `coordinate` has the valid `bom:group:artifact:version` form.

    Args:
      coordinate: Coordinate string from an `install` tag.

    Returns:
      True if `coordinate` starts with `"bom:"` followed by three non-empty colon-separated parts.
    """
    return coordinate.startswith("bom:") and _is_id(coordinate.removeprefix("bom:"), 3)

def _is_id(text, parts):
    """Returns whether `text` consists of exactly `parts` non-empty colon-separated segments.

    Args:
      text: Colon-separated coordinate string (e.g. `"group:artifact"` or `"group:artifact:version"`).
      parts: Expected number of non-empty segments.

    Returns:
      True if `text.split(":")` has length `parts` and no empty segments.
    """
    return len(text.split(":")) == parts and all(text.split(":"))

def root_module_direct_deps(root_tags):
    """The `root_module_direct_deps` and `root_module_direct_dev_deps` for the root module's tags.

    Args:
      root_tags: List of `struct(name = hub_name, dev = bool)` entries for the root module's `install` tags.

    Returns:
      A `(direct_deps, direct_dev_deps)` tuple of hub name lists. A hub is a dev dependency only if
      all of its root tags are dev tags.
    """
    hubs = {}
    for tag in root_tags:
        hubs[tag.name] = hubs.get(tag.name, True) and tag.dev
    return [name for name in hubs if not hubs[name]], [name for name in hubs if hubs[name]]

def fact_key(install):
    """The key of the fact holding the resolution of `install`: its resolution inputs only.

    Hosts and hubs can share a resolution. The key also excludes the resolver binary and its version,
    so upgrading the resolver alone keeps existing facts. We plan to add a host-independent resolver
    version to the key so changes in resolution behavior can invalidate those facts.

    Args:
      install: Merged install `struct` with `coordinates`, `platforms`, `repositories`, and `substitutions`.

    Returns:
      A canonical compact JSON string used as the key in `module_ctx.facts`.
    """
    return json.encode({
        "coordinates": install.coordinates,
        "platforms": install.platforms,
        "repositories": install.repositories,
        "substitutions": install.substitutions,
    })

def host(os_name, arch):
    """The resolver host identifier, e.g. `macos_arm64`; one of `HOSTS` for a supported host.

    Args:
      os_name: `module_ctx.os.name` string.
      arch: `module_ctx.os.arch` string.

    Returns:
      Host string formatted as `"<os>_<cpu>"` (one of `HOSTS` for supported hosts).
    """
    os_name = os_name.lower()
    os = "macos" if os_name.startswith("mac os") else os_name.partition(" ")[0]
    cpu = {"aarch64": "arm64", "amd64": "x64", "x86_64": "x64"}.get(arch, arch)
    return "{}_{}".format(os, cpu)

def resolver_tag_errors(tag):
    """The problems of the `resolver` tag, checked on every evaluation, not only when the resolver is needed.

    Args:
      tag: `resolver` tag object with `urls` (`dict[host -> url]`) and `sha256` (`dict[host -> sha256]`).

    Returns:
      A list of human-readable error strings, empty if `tag` is valid.
    """
    keys = sorted({key: True for key in tag.urls.keys() + tag.sha256.keys()})
    errors = ["the host `{}` is not one of {}".format(key, HOSTS) for key in keys if key not in HOSTS]
    for key in sorted(tag.urls):
        url = tag.urls[key]
        if not url.startswith(("https://", "file://")):
            errors.append("the URL `{}` is neither https:// nor file://".format(url))

        # A downloaded resolver writes the lockfile of everyone: only a pinned one is hermetic.
        if url.startswith("https://") and not tag.sha256.get(key):
            errors.append("the https URL of `{}` needs a `sha256`".format(key))
    return errors

def resolver_source(host, env_url, tag):
    """The resolver binary to download: the env override, then the `resolver` tag, then the pinned release.

    Args:
      host: Host identifier string (e.g. `"macos_arm64"`), see `host()`.
      env_url: Value of `KOTLIN_DEPENDENCIES_RESOLVER_URL`, or None / empty string.
      tag: Validated root `resolver` tag object (with `urls` and `sha256` dicts), or None.

    Returns:
      A `struct(url = str, sha256 = str)` for downloading the binary (`sha256` is `""` when unpinned).
    """
    if env_url:
        if not env_url.startswith(("https://", "file://")):
            fail("KOTLIN_DEPENDENCIES_RESOLVER_URL `{}` is neither https:// nor file://.".format(env_url))
        return struct(url = env_url, sha256 = "")
    if tag and host in tag.urls:
        return struct(url = tag.urls[host], sha256 = tag.sha256.get(host, ""))
    if host in RESOLVER_SHA256:
        extension = ".exe" if host.startswith("windows") else ""
        return struct(url = _RELEASE_URL.format(version = RESOLVER_VERSION, host = host.replace("_", "-"), extension = extension), sha256 = RESOLVER_SHA256[host])
    fail("There is no resolver release for `{}`: give one with `kotlin_dependencies.resolver(urls = ...)` or KOTLIN_DEPENDENCIES_RESOLVER_URL.".format(host))

def repository_credentials(repositories, netrc):
    """Builds the `--repository-credentials-file` entries for repositories with netrc basic auth.

    Args:
      repositories: List of Maven repository URL strings.
      netrc: Parsed netrc `dict[host -> dict]` as returned by `read_netrc` / `read_user_netrc`.

    Returns:
      A list of `{"password": str, "repositoryUrl": str, "username": str}` dicts for repositories
      with a basic-auth netrc entry.
    """
    auth = use_netrc(netrc, repositories, {})
    return [
        {"password": auth[url]["password"], "repositoryUrl": url, "username": auth[url]["login"]}
        for url in repositories
        # The resolver only sends basic authentication; a netrc entry without login is a bearer token for Bazel.
        if auth.get(url, {}).get("type") == "basic"
    ]

def resolver_arguments(install, cache_dir, manifest, credentials_file = None):
    """Builds the resolver CLI arguments (excluding the executable) for one install.

    Args:
      install: Merged install `struct` with `coordinates`, `platforms`, `repositories`, and `substitutions`.
      cache_dir: Path (or string) to the resolver's temporary cache directory.
      manifest: Path (or string) where the resolver writes its output JSON manifest.
      credentials_file: Optional path (or string) to a JSON repository credentials file, or None.

    Returns:
      A list of CLI flag strings to pass to the resolver binary.
    """
    return (
        ["--coordinate={}".format(coordinate) for coordinate in install.coordinates] +
        ["--platform={}".format(platform) for platform in install.platforms] +
        ["--repository={}".format(repository) for repository in install.repositories] +
        ["--substitution={}={}".format(original, sub) for original, sub in install.substitutions.items()] +
        ["--cache-dir={}".format(cache_dir), "--output-manifest-file={}".format(manifest)] +
        (["--repository-credentials-file={}".format(credentials_file)] if credentials_file else [])
    )

def fact_value(manifest):
    """The fact stored for a resolver manifest.

    Not the decoded manifest: Bazel rejects facts nested deeper than 7 levels, and one string per library is one line
    per library in MODULE.bazel.lock.

    Args:
      manifest: Decoded resolver manifest `dict` with a `"libraries"` mapping of
        `library_id -> library dict` (each containing `"variants"`).

    Returns:
      A `dict[library_id -> compact library JSON string]` sorted by `library_id`, omitting
      top-level `askedCoordinates` and `askedRepositories`.
    """
    libraries = manifest.get("libraries", {})
    for library_id, library in libraries.items():
        for variant in library["variants"]:
            if "artifacts" not in variant:
                fail("Invalid manifest format: the `{}` variant of `{}` is missing `artifacts`.".format(variant.get("platform", "unknown"), library_id))
    return {library_id: json.encode(libraries[library_id]) for library_id in sorted(libraries)}
