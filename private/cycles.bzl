"""Breaking dependency cycles in generated hub packages."""

visibility(["//..."])

def break_cycles(edges):
    """Break dependency cycles so the generated targets form a Bazel-valid DAG.

    Why:
      Maven/Gradle metadata (e.g. a compile edge paired with a runtime back-edge) and user
      substitutions can form cycles, which Bazel rejects. Dropping private `deps` before
      `exports` preserves compile-time API edges in mixed cycles. This is a minimal workaround
      until cyclic components are condensed (see JetBrains/bazel-kmp-resolver#21).

    How (processed in sorted name order for determinism; iterative bounded loops because
    Starlark has no recursion or `while`):
      1. Fast path: peel zero-in-degree nodes with Kahn's algorithm over `exports + deps`. If
         all nodes peel, the graph is acyclic and `edges` is returned unchanged.
      2. Export cycles: run a 3-color DFS over `exports` on the unpeeled subgraph and drop
         back-edges to ancestors on the current stack.
      3. Private deps: seed the accepted DAG with surviving `exports`, then keep each `deps`
         edge only if its target cannot already reach the source.

    Args:
      edges: `dict[target_name -> struct(deps = [...], exports = [...])]` keyed by bare target
        name, where `deps` and `exports` contain same-package labels (`:<name>`).

    Returns:
      A `dict[target_name -> struct(deps = [...], exports = [...])]` of the same shape as `edges`
      with enough edges dropped to form a DAG.
    """
    nodes = sorted(edges)
    in_degree = {name: 0 for name in nodes}
    neighbors = {}
    for name in nodes:
        seen = {}
        outgoing = []
        for label in edges[name].exports + edges[name].deps:
            dep = label[1:]
            if dep not in seen:
                seen[dep] = True
                outgoing.append(dep)
                in_degree[dep] += 1
        neighbors[name] = outgoing

    # 1. Fast path: Kahn's peel over the full graph.
    ready = [name for name in nodes if in_degree[name] == 0]
    popped = {}
    for _ in range(len(nodes)):
        if not ready:
            break
        node = ready.pop()
        popped[node] = True
        for dep in neighbors[node]:
            in_degree[dep] -= 1
            if in_degree[dep] == 0:
                ready.append(dep)
    if len(popped) == len(nodes):
        return edges

    # 2. Break pure-export cycles via 3-color DFS (state: 0 = unvisited, 1 = on stack, 2 = done).
    cyclic = [name for name in nodes if name not in popped]
    export_neighbors = {name: [label[1:] for label in edges[name].exports] for name in cyclic}
    total_export_edges = 0
    for name in cyclic:
        total_export_edges += len(export_neighbors[name])
    max_steps = len(cyclic) + total_export_edges + 1
    state = {}
    dropped_exports = {}
    for root in cyclic:
        if root in state:
            continue
        state[root] = 1
        stack = [[root, 0]]
        for _ in range(max_steps):
            if not stack:
                break
            frame = stack[-1]
            node = frame[0]
            index = frame[1]
            deps = export_neighbors[node]
            if index == len(deps):
                state[node] = 2
                stack.pop()
            else:
                frame[1] = index + 1
                dep = deps[index]
                dep_state = state.get(dep, 0)
                if dep_state == 1:
                    dropped_exports[(node, dep)] = True
                elif dep_state == 0:
                    state[dep] = 1
                    stack.append([dep, 0])

    # 3. Seed the accepted DAG with surviving exports, then keep non-cycle-closing private deps.
    accepted = {}
    kept_exports = {}
    for name in cyclic:
        exports = [label for label in edges[name].exports if (name, label[1:]) not in dropped_exports]
        kept_exports[name] = exports
        accepted[name] = [label[1:] for label in exports]

    result = dict(edges)
    for name in cyclic:
        deps = []
        for label in edges[name].deps:
            dep = label[1:]
            if not _reachable(accepted, dep, name):
                deps.append(label)
                if dep not in accepted[name]:
                    accepted[name].append(dep)
        result[name] = struct(deps = deps, exports = kept_exports[name])
    return result

def _reachable(adj, start, target):
    """Returns whether `target` is reachable from `start` in the directed graph `adj`.

    Args:
      adj: `dict[target_name -> list[target_name]]` adjacency list using bare target names.
      start: Bare target name to start traversal from.
      target: Bare target name to search for.

    Returns:
      True if there is a directed path from `start` to `target` (including `start == target`),
      False otherwise.
    """
    if start == target:
        return True
    seen = {start: True}
    stack = [start]
    for _ in range(len(adj)):
        if not stack:
            return False
        node = stack.pop()
        for neighbor in adj[node]:
            if neighbor == target:
                return True
            if neighbor not in seen:
                seen[neighbor] = True
                stack.append(neighbor)
    return False
