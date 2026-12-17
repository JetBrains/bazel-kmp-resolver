# Contributing

## Release instructions

> Tag format is `^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+([.-][0-9A-Za-z]+)*)?$`

- Trigger https://github.com/JetBrains/bazel-kmp-resolver/actions/workflows/publish.yml manually setting the version in
  the tag input field
    - OR, push a tag using `git` CLI directly
- That will trigger a CI that will create a new immutable release with the relevant artifacts attached: the native
  binaries of the resolver and `rules_kotlin_dependencies-<tag>.tar.gz`, the rules stamped to default to those binaries.
- Then pin the new resolver on main, so that users of the sources (`git_override` of a commit on main after the pin
  commit) get it too; the release tag itself points at the commit before the pin. The workflow does not push:

  ```shell
  gh release download <tag> --pattern 'bazel-kmp-resolver-*' --dir <dir>
  tools/release/stamp.sh --pin-only <tag> <dir>
  ```

  and commit `private/resolver_release.bzl`.
