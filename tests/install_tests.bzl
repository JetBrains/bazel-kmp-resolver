"""Unit tests of private/install.bzl: merging the install tags, the fact key and the resolver run."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//private:install.bzl",
    "GOOGLE_MAVEN",
    "HOSTS",
    "MAVEN_CENTRAL",
    "fact_key",
    "fact_value",
    "host",
    "install_errors",
    "merge_installs",
    "merge_overrides",
    "repository_credentials",
    "resolver_arguments",
    "resolver_source",
    "resolver_tag_errors",
    "root_module_direct_deps",
)
load("//private:resolver_release.bzl", "RESOLVER_SHA256", "RESOLVER_VERSION")

def _tag(name = "kotlin_deps", coordinates = ["a:a:1"], platforms = [], repositories = [], substitutions = {}, fetch_sources = False):
    """Builds a fake `install` tag struct with defaults for unit tests.

    Args:
      name: Hub repository name string.
      coordinates: List of Maven coordinate strings.
      platforms: List of platform name strings.
      repositories: List of Maven repository URL strings.
      substitutions: `dict[group_artifact -> group_artifact_version]` substitutions.
      fetch_sources: Bool; whether to fetch source jars.

    Returns:
      A `struct(name, coordinates, platforms, repositories, substitutions, fetch_sources)`.
    """
    return struct(
        name = name,
        coordinates = coordinates,
        platforms = platforms,
        repositories = repositories,
        substitutions = substitutions,
        fetch_sources = fetch_sources,
    )

def _install(coordinates = ["a:a:1"], platforms = ["jvm"], substitutions = {}):
    """Builds a minimal install struct for `install_errors` tests.

    Args:
      coordinates: List of Maven coordinate strings.
      platforms: List of platform name strings.
      substitutions: `dict[group_artifact -> group_artifact_version]` substitutions.

    Returns:
      A `struct(coordinates, platforms, substitutions)`.
    """
    return struct(coordinates = coordinates, platforms = platforms, substitutions = substitutions)

def _merge_installs_test(ctx):
    """Verifies merging tags by hub name: sorted coordinates/platforms, ordered deduplicated repos, unioned substitutions.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    installs = merge_installs([
        _tag(coordinates = ["b:b:1", "a:a:1"], repositories = ["https://r1", "https://r2"], substitutions = {"x:x": "y:y:1"}),
        _tag(name = "other", coordinates = ["c:c:1"]),
        _tag(
            coordinates = ["a:a:1"],
            platforms = ["ios_arm64", "jvm"],
            repositories = ["https://r2", "https://r0"],
            substitutions = {"z:z": "w:w:1"},
            fetch_sources = True,
        ),
    ])
    asserts.equals(env, ["kotlin_deps", "other"], sorted(installs))
    install = installs["kotlin_deps"]
    asserts.equals(env, ["a:a:1", "b:b:1"], install.coordinates)
    asserts.equals(env, ["ios_arm64", "jvm"], install.platforms)
    asserts.equals(env, ["https://r1", "https://r2", "https://r0"], install.repositories)
    duplicate = _tag(coordinates = ["b:b:1"], repositories = ["https://r0", "https://r1"])
    asserts.equals(env, fact_key(install), fact_key(merge_installs([install, duplicate])["kotlin_deps"]))
    asserts.equals(env, {"x:x": "y:y:1", "z:z": "w:w:1"}, install.substitutions)
    asserts.true(env, install.fetch_sources)
    asserts.false(env, installs["other"].fetch_sources)
    return unittest.end(env)

merge_installs_test = unittest.make(_merge_installs_test)

def _override_module(root, platforms, target):
    """Builds a fake `bazel_module` struct carrying one `override` tag for `a:b` in hub `deps`.

    Args:
      root: Bool; whether this module is the root module (`is_root`).
      platforms: List of platform names targeted by the override (empty for all platforms).
      target: Replacement `Label`.

    Returns:
      A `struct(is_root = bool, tags = struct(override = [tag]))`.
    """
    tag = struct(name = "deps", coordinates = "a:b", platforms = platforms, target = target)
    return struct(is_root = root, tags = struct(override = [tag]))

def _merge_overrides_test(ctx):
    """Verifies root override precedence, platform expansion, and isolation from `fact_key`.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    installs = merge_installs([_tag(name = "deps", platforms = ["jvm", "android", "ios_arm64"]), _tag()])
    key = fact_key(installs["deps"])
    root = _override_module(True, ["android", "jvm"], Label("//:root"))
    dependency = _override_module(False, [], Label("//:default"))
    asserts.equals(env, {
        ("deps", "android"): {"a:b": Label("//:root")},
        ("deps", "jvm"): {"a:b": Label("//:root")},
        ("deps", "ios_arm64"): {"a:b": Label("//:default")},
    }, merge_overrides(installs, [root, dependency, dependency]))
    asserts.equals(env, key, fact_key(installs["deps"]))
    return unittest.end(env)

merge_overrides_test = unittest.make(_merge_overrides_test)

def _merge_defaults_test(ctx):
    """Verifies that platform defaults apply per tag while repository defaults apply after merging all tags.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    install = merge_installs([
        _tag(platforms = ["android"], repositories = ["https://google"]),
        _tag(coordinates = ["b:b:1"]),
        _tag(coordinates = [], repositories = ["https://private"], substitutions = {"x:x": "y:y:1"}),
    ])["kotlin_deps"]
    asserts.equals(env, ["android", "jvm"], install.platforms)
    asserts.equals(env, ["https://google", "https://private"], install.repositories)
    asserts.equals(env, {"x:x": "y:y:1"}, install.substitutions)

    install = merge_installs([_tag(platforms = ["ios_arm64"], repositories = ["https://google"]), _tag(coordinates = [], fetch_sources = True)])["kotlin_deps"]
    asserts.equals(env, ["ios_arm64"], install.platforms)
    asserts.equals(env, ["https://google"], install.repositories)
    asserts.true(env, install.fetch_sources)
    return unittest.end(env)

merge_defaults_test = unittest.make(_merge_defaults_test)

def _repository_defaults_test(ctx):
    """Verifies default Maven Central / Google Maven selection and override by explicit repositories.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    installs = merge_installs([
        _tag(name = "android", platforms = ["android"]),
        _tag(name = "mixed"),
        _tag(name = "mixed", coordinates = [], platforms = ["android"]),
        _tag(name = "jvm"),
        _tag(name = "native", platforms = ["ios_arm64"]),
    ])
    asserts.equals(env, [MAVEN_CENTRAL, GOOGLE_MAVEN], installs["android"].repositories)
    asserts.equals(env, [MAVEN_CENTRAL, GOOGLE_MAVEN], installs["mixed"].repositories)
    asserts.equals(env, [MAVEN_CENTRAL], installs["jvm"].repositories)
    asserts.equals(env, [MAVEN_CENTRAL], installs["native"].repositories)

    android = _tag(platforms = ["android"])
    explicit = _tag(coordinates = [], repositories = ["https://mirror", GOOGLE_MAVEN])
    for tags in [[android, explicit], [explicit, android]]:
        asserts.equals(env, explicit.repositories, merge_installs(tags)["kotlin_deps"].repositories)
    return unittest.end(env)

repository_defaults_test = unittest.make(_repository_defaults_test)

def _fact_key_test(ctx):
    """Verifies `fact_key` ignores hub name, `fetch_sources`, and coordinate/platform order, while preserving repo order.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    key = fact_key(merge_installs([_tag(coordinates = ["a:a:1", "b:b:1"], platforms = ["jvm", "android"])])["kotlin_deps"])
    same = fact_key(merge_installs([_tag(name = "other", coordinates = ["b:b:1", "a:a:1"], platforms = ["android", "jvm"], fetch_sources = True)])["other"])
    asserts.equals(env, key, same)
    asserts.equals(env, '{"coordinates":["a:a:1","b:b:1"],"platforms":["android","jvm"],"repositories":["https://repo1.maven.org/maven2","https://dl.google.com/dl/android/maven2"],"substitutions":{}}', key)
    reordered = fact_key(merge_installs([_tag(repositories = ["https://r2", "https://r1"])])["kotlin_deps"])
    asserts.false(env, reordered == fact_key(merge_installs([_tag(repositories = ["https://r1", "https://r2"])])["kotlin_deps"]))
    return unittest.end(env)

fact_key_test = unittest.make(_fact_key_test)

def _install_errors_test(ctx):
    """Verifies pre-resolution validation of empty coordinates, malformed coordinates/substitutions, and unsupported platforms.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    asserts.equals(env, [], install_errors(_install(platforms = ["android", "ios_arm64", "jvm"], substitutions = {"x:x": "y:y:1"})))
    asserts.equals(env, ["no `coordinates` in any tag"], install_errors(_install(coordinates = [])))
    asserts.equals(env, [
        "the coordinate `a:a` is not `group:artifact:version`",
        "the coordinate `a::1` is not `group:artifact:version`",
        "the coordinate `a:a:1:x` is not `group:artifact:version`",
    ], install_errors(_install(coordinates = ["a:a", "a::1", "a:a:1:x"])))
    asserts.equals(env, [
        "the substitution `x:x:1` -> `y:y:1` is not `group:artifact` -> `group:artifact:version`",
        "the substitution `z:z` -> `w:w` is not `group:artifact` -> `group:artifact:version`",
    ], install_errors(_install(substitutions = {"x:x:1": "y:y:1", "z:z": "w:w"})))
    for platform in ["js", "wasm_js", "wasmjs"]:
        asserts.true(env, "not supported yet" in install_errors(_install(platforms = [platform]))[0])
    return unittest.end(env)

install_errors_test = unittest.make(_install_errors_test)

def _bom_coordinates_test(ctx):
    """Verifies `bom:group:artifact:version` coordinates and versionless `group:artifact` validation across merged tags.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    bom = "bom:org.jetbrains.kotlinx:kotlinx-coroutines-bom:1.10.2"
    versionless = "org.jetbrains.kotlinx:kotlinx-coroutines-core"
    versioned = "io.ktor:ktor-utils:3.0.0"

    asserts.equals(env, [], install_errors(_install(coordinates = [bom, versionless, versioned])))
    asserts.equals(env, [], install_errors(_install(coordinates = [bom])))

    # A BOM in one tag unlocks versionless coordinates in another tag merged into the same hub.
    merged = merge_installs([
        _tag(coordinates = [bom]),
        _tag(coordinates = [versionless]),
    ])["kotlin_deps"]
    asserts.equals(env, [bom, versionless], merged.coordinates)
    asserts.equals(env, [
        "--coordinate={}".format(bom),
        "--coordinate={}".format(versionless),
        "--platform=jvm",
        "--repository={}".format(MAVEN_CENTRAL),
        "--cache-dir=/w/cache",
        "--output-manifest-file=/w/manifest.json",
    ], resolver_arguments(merged, "/w/cache", "/w/manifest.json"))
    asserts.true(env, bom in fact_key(merged))

    # Malformed BOM coordinates and malformed library coordinates are rejected.
    asserts.equals(env, [
        "the coordinate `bom:` is not `bom:group:artifact:version`",
        "the coordinate `bom:a:a` is not `bom:group:artifact:version`",
        "the coordinate `bom:a::1` is not `bom:group:artifact:version`",
        "the coordinate `bom:a:a:1:x` is not `bom:group:artifact:version`",
        "the coordinate `a:a` is not `group:artifact:version`",
    ], install_errors(_install(coordinates = ["bom:", "bom:a:a", "bom:a::1", "bom:a:a:1:x", "a:a"])))
    asserts.equals(env, [
        "the coordinate `onlygroup` is not `group:artifact:version` or `group:artifact`",
        "the coordinate `a::1` is not `group:artifact:version` or `group:artifact`",
        "the coordinate `a:a:1:x` is not `group:artifact:version` or `group:artifact`",
    ], install_errors(_install(coordinates = [bom, "onlygroup", "a::1", "a:a:1:x"])))
    return unittest.end(env)

bom_coordinates_test = unittest.make(_bom_coordinates_test)

def _root_module_direct_deps_test(ctx):
    """Verifies a root hub is classified as a dev dependency only if all of its root tags are dev tags.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    asserts.equals(env, (["main", "mixed"], ["dev"]), root_module_direct_deps([
        struct(name = "main", dev = False),
        struct(name = "dev", dev = True),
        struct(name = "mixed", dev = True),
        struct(name = "mixed", dev = False),
        struct(name = "dev", dev = True),
    ]))
    asserts.equals(env, ([], []), root_module_direct_deps([]))
    return unittest.end(env)

root_module_direct_deps_test = unittest.make(_root_module_direct_deps_test)

def _host_test(ctx):
    """Verifies mapping `module_ctx.os` names and architectures to resolver host identifiers.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    asserts.equals(env, "macos_arm64", host("Mac OS X", "aarch64"))
    asserts.equals(env, "macos_x64", host("mac os x", "x86_64"))
    asserts.equals(env, "linux_x64", host("Linux", "amd64"))
    asserts.equals(env, "linux_arm64", host("linux", "aarch64"))
    asserts.equals(env, "windows_x64", host("Windows 11", "amd64"))
    asserts.equals(env, "windows_arm64", host("Windows 11", "aarch64"))
    asserts.equals(env, "freebsd_riscv64", host("FreeBSD", "riscv64"))
    return unittest.end(env)

host_test = unittest.make(_host_test)

def _resolver_source_test(ctx):
    """Verifies resolver binary selection precedence: env override > `resolver` tag > pinned release.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    tag = struct(urls = {"linux_x64": "https://example.com/r", "macos_x64": "file:///r"}, sha256 = {"linux_x64": "abc"})
    asserts.equals(env, struct(url = "file:///e", sha256 = ""), resolver_source("linux_x64", "file:///e", tag))
    asserts.equals(env, struct(url = "https://example.com/r", sha256 = "abc"), resolver_source("linux_x64", None, tag))
    asserts.equals(env, struct(url = "file:///r", sha256 = ""), resolver_source("macos_x64", None, tag))
    release = "https://github.com/JetBrains/bazel-kmp-resolver/releases/download/{}/bazel-kmp-resolver-windows-x64.exe".format(RESOLVER_VERSION)
    asserts.equals(env, struct(url = release, sha256 = RESOLVER_SHA256["windows_x64"]), resolver_source("windows_x64", None, tag))
    asserts.equals(env, RESOLVER_SHA256["macos_arm64"], resolver_source("macos_arm64", "", None).sha256)
    asserts.equals(env, struct(url = "file:///r", sha256 = ""), resolver_source("windows_arm64", None, struct(urls = {"windows_arm64": "file:///r"}, sha256 = {})))
    return unittest.end(env)

resolver_source_test = unittest.make(_resolver_source_test)

def _resolver_tag_errors_test(ctx):
    """Verifies `resolver` tag validation for unknown hosts, invalid URL schemes, and missing `sha256` on https URLs.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    asserts.equals(env, [], resolver_tag_errors(struct(urls = {"linux_x64": "https://example.com/r", "macos_x64": "file:///r"}, sha256 = {"linux_x64": "abc"})))
    asserts.equals(env, [
        "the host `macos-arm64` is not one of {}".format(HOSTS),
        "the host `x` is not one of {}".format(HOSTS),
        "the URL `http://example.com/r` is neither https:// nor file://",
        "the https URL of `macos_x64` needs a `sha256`",
    ], resolver_tag_errors(struct(
        urls = {"linux_x64": "http://example.com/r", "macos_x64": "https://example.com/r", "macos-arm64": "file:///r"},
        sha256 = {"x": "abc"},
    )))
    return unittest.end(env)

resolver_tag_errors_test = unittest.make(_resolver_tag_errors_test)

def _repository_credentials_test(ctx):
    """Verifies only repositories with a netrc basic-auth login receive credentials (token-only entries are skipped).

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    netrc = {"private.example.com": {"login": "user", "password": "secret"}, "token.example.com": {"password": "token"}}
    asserts.equals(
        env,
        [{"password": "secret", "repositoryUrl": "https://private.example.com/maven", "username": "user"}],
        repository_credentials(["https://repo1.maven.org/maven2", "https://private.example.com/maven", "https://token.example.com/maven"], netrc),
    )
    return unittest.end(env)

repository_credentials_test = unittest.make(_repository_credentials_test)

def _resolver_arguments_test(ctx):
    """Verifies CLI flag formatting of `resolver_arguments`, including the optional credentials file flag.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    install = merge_installs([_tag(coordinates = ["a:a:1"], platforms = ["jvm", "ios_arm64"], substitutions = {"x:x": "y:y:1"})])["kotlin_deps"]
    asserts.equals(env, [
        "--coordinate=a:a:1",
        "--platform=ios_arm64",
        "--platform=jvm",
        "--repository=https://repo1.maven.org/maven2",
        "--substitution=x:x=y:y:1",
        "--cache-dir=/w/cache",
        "--output-manifest-file=/w/manifest.json",
    ], resolver_arguments(install, "/w/cache", "/w/manifest.json"))
    asserts.equals(env, "--repository-credentials-file=/w/credentials.json", resolver_arguments(install, "/w/cache", "/w/manifest.json", "/w/credentials.json")[-1])
    return unittest.end(env)

resolver_arguments_test = unittest.make(_resolver_arguments_test)

def _fact_value_test(ctx):
    """Verifies `fact_value` encodes one compact JSON string per library without top-level metadata.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    library = {"id": "a:a:1", "variants": [{"artifacts": [], "platform": "jvm"}]}
    manifest = {"askedCoordinates": ["a:a:1"], "askedRepositories": ["https://r"], "libraries": {"a:a:1": library}}
    asserts.equals(env, {"a:a:1": '{"id":"a:a:1","variants":[{"artifacts":[],"platform":"jvm"}]}'}, fact_value(manifest))
    return unittest.end(env)

fact_value_test = unittest.make(_fact_value_test)

def install_test_suite(name):
    """Declares the `private/install.bzl` unit test suite.

    Args:
      name: Name of the generated `test_suite` target.
    """
    unittest.suite(
        name,
        merge_installs_test,
        merge_overrides_test,
        merge_defaults_test,
        repository_defaults_test,
        fact_key_test,
        install_errors_test,
        bom_coordinates_test,
        root_module_direct_deps_test,
        host_test,
        resolver_source_test,
        resolver_tag_errors_test,
        repository_credentials_test,
        resolver_arguments_test,
        fact_value_test,
    )
