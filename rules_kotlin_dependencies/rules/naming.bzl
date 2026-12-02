"""Maven coordinate and Bazel name utilities, ported from intellij-community's `fleet/build/rules/kmp.bzl`.

Target names are lowercased with every character that is not a letter, digit, or `_` replaced by
one `_` (`io.ktor:ktor-client-core-jvm:3.6.0` → `io_ktor_ktor_client_core_jvm_3_6_0`); repository
name parts keep the case and replace dots and dashes by `_`.
"""

# =============================================================================
# TUTORIAL — rules/naming.bzl
#
# A STARLARK PRIMER, since this is the first .bzl file you meet: Starlark is
# Bazel's configuration language — a small, deterministic Python dialect. No
# classes, no while loops, no recursion, no I/O. The data types are the
# familiar ones plus `struct` (a frozen field bag) and `depset` (a dedupli-
# cating nested set, met later in rules/imports/). `fail(msg)` aborts the
# whole evaluation with an error — the Gradle equivalent of throwing from a
# configuration block; every failure message in this codebase aims to name
# what to change. A .bzl file is a library: it exports symbols that other
# files import with `load("//path:file.bzl", "symbol")` — resolved statically,
# before any code runs. Everything in this file is pure: no Bazel context
# objects, so it is callable at every phase of a build.
#
# WHY THIS FILE EXISTS: the resolver speaks Maven (`group:artifact:version`)
# and the manifest speaks module ids (`group:artifact`); Bazel speaks *target*
# names and *repository* names — both restricted character sets. This file is
# the single translation table, so naming decisions stay consistent across
# the extension, the repository registration, and the generated BUILD files.
#
# TWO NAMING REGIMES (a deliberate design choice inherited from intellij):
#   * target names — lowercased, everything non [a-z0-9_] collapsed to `_`.
#     Users type these in BUILD `deps`, so uniform and predictable wins.
#   * repository name parts — case kept, each `.` and `-` individually `_`.
#     Repository names are internal plumbing; keeping case keeps
#     `AndroidX.annotation` and `androidx.annotation` distinguishable at a
#     glance. Forcing each separator separately means adjacent ones stay
#     distinct (`a.-b` → `a__b`, not `a_b`).
# =============================================================================

# -----------------------------------------------------------------------------
# sanitize_name_part(value, allowed, lowercase, force_separator_chars) —
# the one sanitizer both naming regimes are built on.
#
# Walks [value] character by character (by index — Starlark strings are NOT
# iterable, `value[i]` is the way to index). Characters in [allowed] are kept;
# any other character becomes `_`, but CONSECUTIVE replaced characters collapse
# into a single `_`, and leading/trailing ones are stripped — so `a..b--c`
# becomes `a_b_c`, not `a__b__c`.
#
# [force_separator_chars] opts specific characters out of the collapsing:
# they are replaced even when the previous character already was a separator.
# The repository regime uses this for `.` and `-`, so each dot and dash always
# yields its own `_`, even next to another separator (`a.-b` → `a__b`).
#
# Gradle lens: nothing this fancy exists there — this is the cost of Bazel
# target names being identifiers rather than free-form strings.
# -----------------------------------------------------------------------------
def sanitize_name_part(value, allowed, lowercase = False, force_separator_chars = ""):
    """Replaces every character of [value] that is not [allowed] by a single `_`.

    Consecutive replaced characters collapse into one `_`, and leading/trailing ones are stripped.
    Characters in [force_separator_chars] are replaced even when the previous character already was
    a separator. With [lowercase], allowed characters are lowercased.
    """
    chars = []
    previous_was_separator = False
    for i in range(len(value)):
        c = value[i]
        if c in allowed:
            chars.append(c.lower() if lowercase else c)
            previous_was_separator = False
        elif c in force_separator_chars or not previous_was_separator:
            # Either the character is a forced separator (never collapse it
            # into the previous one), or the previous character was kept, so
            # this `_` starts a fresh separator run.
            chars.append("_")
            previous_was_separator = True

    # `strip("_")` trims separators at both ends: a leading digit or letter is
    # not required by Bazel, but a target named `_foo` would be awkward.
    return "".join(chars).strip("_")

# The character set of Bazel target names in generated BUILD files.
_TARGET_NAME_ALLOWED_CHARS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"

# The character set of Bazel repository names: same set, but the regime keeps
# case (see the file banner) and forces `.` and `-` to individual `_`.
_REPOSITORY_NAME_ALLOWED_CHARS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"

# -----------------------------------------------------------------------------
# build_target_name(value) — a Maven coordinate or module id as a BUILD target
# name, version included.
#
# This names the REAL generated targets, one per platform-specific variant:
# `io.ktor:ktor-client-core-jvm:3.6.0` → `io_ktor_ktor_client_core_jvm_3_6_0`.
# Versionless conveniences around them (aliases) are built by
# versionless_target_name below. Callers: rules/materialize.bzl.
# -----------------------------------------------------------------------------
def build_target_name(value):
    """The Bazel target name of a Maven coordinate or module id: lowercase, version included."""
    return sanitize_name_part(
        value,
        allowed = _TARGET_NAME_ALLOWED_CHARS,
        lowercase = True,
    )

# -----------------------------------------------------------------------------
# repository_name_part(value) — a coordinate part (or an npm package name) as a
# repository name part.
#
# Callers: rules/repositories.bzl, which names the per-artifact download
# repositories. Dashes and dots each become one `_`, case is kept, so
# `js-joda-time` → `js_joda_time` and `3.2.0` → `3_2_0`.
# -----------------------------------------------------------------------------
def repository_name_part(value):
    """The Bazel repository name part of a Maven coordinate part or an NPM package name: case kept,
    dashes and dots replaced by `_` so that repository names read with underscores throughout."""
    return sanitize_name_part(
        value,
        allowed = _REPOSITORY_NAME_ALLOWED_CHARS,
        force_separator_chars = ".-",
    )

# -----------------------------------------------------------------------------
# maven_coordinate_parts(coordinate) — parse `group:artifact:version`.
#
# Gradle lens: you know this — it validates the shape of a
# ModuleComponentIdentifier; anything else is a user error in the install tag,
# so it fails naming the offending string.
# -----------------------------------------------------------------------------
def maven_coordinate_parts(coordinate):
    """Splits a `group:artifact:version` coordinate, failing on anything else."""
    parts = coordinate.split(":")
    if len(parts) != 3 or not parts[0] or not parts[1] or not parts[2]:
        fail("Expected Maven coordinate group:artifact:version, got: %s" % coordinate)
    return parts

# -----------------------------------------------------------------------------
# maven_module_id(maven_id) — the `group:artifact` module id of a coordinate.
#
# The manifest's dependency edges are module ids; the umbrella keying of
# libraries is by coordinate. Gradle lens: ModuleIdentifier vs
# ModuleComponentIdentifier. Accepts both shapes on input because manifest
# fields mix them; validate_maven_module_id is the strict counterpart for user
# input where a version would be a mistake.
# -----------------------------------------------------------------------------
def maven_module_id(maven_id):
    """The `group:artifact` module id of a `group:artifact[:version]` id."""
    parts = maven_id.split(":")
    if len(parts) != 2 and len(parts) != 3:
        fail("Expected Maven module group:artifact or coordinate group:artifact:version, got: %s" % maven_id)
    if not parts[0] or not parts[1]:
        fail("Expected Maven module group:artifact or coordinate group:artifact:version, got: %s" % maven_id)
    if len(parts) == 3 and not parts[2]:
        fail("Expected Maven coordinate group:artifact:version, got: %s" % maven_id)
    return "%s:%s" % (parts[0], parts[1])

# -----------------------------------------------------------------------------
# validate_maven_module_id(module_id) — fail unless strictly `group:artifact`.
#
# Used by the extension to check user-declared substitutions: a versioned
# substitution key would be silently ignored by the resolver, so it is
# rejected up front with a message instead.
# -----------------------------------------------------------------------------
def validate_maven_module_id(module_id):
    parts = module_id.split(":")
    if len(parts) != 2 or not parts[0] or not parts[1]:
        fail("Expected Maven module group:artifact, got: %s" % module_id)

# -----------------------------------------------------------------------------
# versionless_target_name(coordinate) — the ALIAS name of a library.
#
# The whole point: consumers write deps once, without knowing which version
# was resolved or which KMP umbrella module publishes the platform variant.
# Gradle lens: exactly the stability a version catalog alias gives you
# (`libs.coroutines.core`), except the alias target also papers over the KMP
# umbrella vs variant module distinction (io.ktor:ktor-client-core vs
# io.ktor:ktor-client-core-jvm).
#
# The aliasing itself — including which aliases are ambiguous and dropped —
# lives in rules/materialize.bzl; this only computes the name.
# -----------------------------------------------------------------------------
def versionless_target_name(coordinate):
    """The versionless target name of a Maven coordinate or module id (its module id's target name)."""
    return build_target_name(maven_module_id(coordinate))

# -----------------------------------------------------------------------------
# basename_from_url(url) — the file name of a URL.
#
# Used to name downloaded artifacts and to sniff classifiers from file names.
# Query and fragment are stripped first: Maven repository URLs may carry them
# and the file name must be the last path segment only. Note the explicit
# separators: Starlark's split() REQUIRES its separator argument, unlike
# Python, and `1` as the second argument caps the number of splits.
# -----------------------------------------------------------------------------
def basename_from_url(url):
    """The file name of a URL, ignoring its query and fragment, if any."""
    stripped = url.split("?", 1)[0].split("#", 1)[0]
    return stripped.rsplit("/", 1)[-1]

# -----------------------------------------------------------------------------
# strip_file_extension(basename) — the file name without its last extension.
#
# `rsplit(".", 1)` splits on the LAST dot only (`foo.bar-1.0.jar` →
# `foo.bar-1.0`); a name with no dot is returned unchanged (a classifier-less
# artifact file could be exactly that).
# -----------------------------------------------------------------------------
def strip_file_extension(basename):
    if "." not in basename:
        return basename
    return basename.rsplit(".", 1)[0]

# -----------------------------------------------------------------------------
# artifact_classifier(basename, artifact_id, version) — the Maven classifier
# of an artifact file name, `""` when it has none.
#
# A Maven artifact is `<artifactId>-<version>[-<classifier>].<ext>`; given the
# file name and the coordinate parts, the classifier is the remainder. This
# deliberate under-interpretation matters: a variant may publish SEVERAL
# source-like jars — coroutines famously ships both `-sources.jar` and
# `-samples-sources.jar`. This returns the raw suffix (`sources`,
# `samples-sources`); the callers disambiguate:
#   * rules/manifest.bzl source_jar() keeps only the plain `sources`
#     classifier,
#   * rules/repositories.bzl embeds the raw suffix in the repository name,
#     so two source jars of one library get two distinct repositories.
# Anything not matching `<artifactId>-<version>` at all is returned as-is —
# the resolver guarantees the shape, so that is a "cannot happen" path that
# still degrades into a unique name instead of a collision.
# -----------------------------------------------------------------------------
def artifact_classifier(basename, artifact_id, version):
    """The Maven classifier of an artifact file name, `""` when it has none.

    Only the well-known classifier is kept: `foo-jvm-1.0-sources.jar` has the classifier `sources`,
    other suffixes (e.g. `-samples-sources`) are returned as-is for the caller to disambiguate.
    """
    stem = strip_file_extension(basename)
    prefix = "%s-%s" % (artifact_id, version)
    if stem == prefix:
        return ""
    if stem.startswith(prefix + "-"):
        return stem[len(prefix) + 1:]
    return stem
