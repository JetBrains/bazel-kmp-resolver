"""Unit tests of private/cycles.bzl: breaking dependency cycles while preserving exports."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//private:cycles.bzl", "break_cycles")

def _node(deps = [], exports = []):
    """Builds an edges struct for one target in `break_cycles` tests.

    Args:
      deps: List of bare target names for private dependencies.
      exports: List of bare target names for exported dependencies.

    Returns:
      A `struct(deps = [...], exports = [...])` with `":"`-prefixed same-package labels.
    """
    return struct(
        deps = [":" + dep for dep in deps],
        exports = [":" + export for export in exports],
    )

def _acyclic_unchanged_test(ctx):
    """Verifies that an acyclic dependency graph is returned unchanged by `break_cycles`.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    edges = {
        "a": _node(deps = ["c"], exports = ["b"]),
        "b": _node(exports = ["c"]),
        "c": _node(),
    }
    asserts.equals(env, edges, break_cycles(edges))
    return unittest.end(env)

acyclic_unchanged_test = unittest.make(_acyclic_unchanged_test)

def _mixed_cycle_drops_private_dep_test(ctx):
    """Verifies that mixed export/dep cycles drop private `deps` before `exports`.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    grpc = break_cycles({
        "xds": _node(exports = ["core", "util"]),
        "core": _node(deps = ["util"], exports = ["api"]),
        "util": _node(exports = ["api", "core"]),
        "api": _node(),
    })
    asserts.equals(env, {
        "xds": _node(exports = ["core", "util"]),
        "core": _node(exports = ["api"]),
        "util": _node(exports = ["api", "core"]),
        "api": _node(),
    }, grpc)

    # A 3-node mixed cycle also drops the single private dep regardless of alphabetical order.
    mixed = break_cycles({
        "a": _node(exports = ["b"]),
        "b": _node(deps = ["c"]),
        "c": _node(exports = ["a"]),
    })
    asserts.equals(env, {
        "a": _node(exports = ["b"]),
        "b": _node(),
        "c": _node(exports = ["a"]),
    }, mixed)
    return unittest.end(env)

mixed_cycle_drops_private_dep_test = unittest.make(_mixed_cycle_drops_private_dep_test)

def _pure_and_intersecting_cycles_test(ctx):
    """Verifies deterministic cycle breaking on pure-export, pure-dep, and intersecting cycles.

    Args:
      ctx: Unit test rule context (`ctx`).

    Returns:
      `unittest.end(env)` provider list.
    """
    env = unittest.begin(ctx)
    export_cycle = break_cycles({
        "a": _node(exports = ["b"]),
        "b": _node(exports = ["c"]),
        "c": _node(exports = ["a"]),
    })
    asserts.equals(env, {
        "a": _node(exports = ["b"]),
        "b": _node(exports = ["c"]),
        "c": _node(),
    }, export_cycle)

    dep_cycle = break_cycles({
        "a": _node(deps = ["b"]),
        "b": _node(deps = ["a"]),
    })
    asserts.equals(env, {
        "a": _node(deps = ["b"]),
        "b": _node(),
    }, dep_cycle)

    intersecting = break_cycles({
        "a": _node(exports = ["b"]),
        "b": _node(exports = ["a", "c"]),
        "c": _node(exports = ["b"]),
    })
    asserts.equals(env, {
        "a": _node(exports = ["b"]),
        "b": _node(exports = ["c"]),
        "c": _node(),
    }, intersecting)
    return unittest.end(env)

pure_and_intersecting_cycles_test = unittest.make(_pure_and_intersecting_cycles_test)

def cycles_test_suite(name):
    """Declares the `private/cycles.bzl` unit test suite.

    Args:
      name: Name of the generated `test_suite` target.
    """
    unittest.suite(
        name,
        acyclic_unchanged_test,
        mixed_cycle_drops_private_dep_test,
        pure_and_intersecting_cycles_test,
    )
