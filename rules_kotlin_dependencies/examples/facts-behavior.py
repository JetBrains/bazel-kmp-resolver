"""Exercise a real resolver, two credential helpers, and Bazel's lockfile in an isolated consumer."""

from functools import partial
import hashlib
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Thread
import zipfile


RULES = Path(__file__).resolve().parents[1]
TARGET = "@testing_jvm//:example_library_1_import"


def publish(repository, name, content):
    directory = repository / "example" / name / "1"
    directory.mkdir(parents=True, exist_ok=True)
    pom = directory / f"{name}-1.pom"
    pom.write_text(
        '<project xmlns="http://maven.apache.org/POM/4.0.0"><modelVersion>4.0.0</modelVersion>'
        f"<groupId>example</groupId><artifactId>{name}</artifactId><version>1</version></project>"
    )
    jar = directory / f"{name}-1.jar"
    with zipfile.ZipFile(jar, "w") as archive:
        archive.writestr("version.txt", content)
    for artifact in (pom, jar):
        for algorithm in ("sha512", "sha256", "sha1", "md5"):
            digest = hashlib.new(algorithm, artifact.read_bytes()).hexdigest()
            Path(f"{artifact}.{algorithm}").write_text(digest)
    return jar


class MavenRepository(SimpleHTTPRequestHandler):
    def send_head(self):
        token = self.headers.get("Authorization")
        self.server.requests.append((token, self.command, self.path))
        if token not in ("Bearer resolver", "Bearer downloader"):
            self.send_error(401)
            return None
        return super().send_head()

    def log_message(self, *_):
        pass


def credential_helper(workspace, client):
    body = json.dumps({"headers": {"Authorization": [f"Bearer {client}"]}})
    if os.name == "nt":
        helper = workspace / f"{client}.cmd"
        helper.write_text(f"@echo off\nset /p request=\necho {body}\n")
    else:
        helper = workspace / client
        helper.write_text(f"#!/bin/sh\ncat >/dev/null\nprintf '%s\\n' '{body}'\n")
        helper.chmod(0o755)
    return helper


def exercise(workspace, repository, server, binary):
    bazel = shutil.which("bazel") or shutil.which("bazelisk")
    if not bazel:
        raise RuntimeError("Install Bazel or Bazelisk to run the facts integration test")
    output_base = workspace.parent / "bazel-output"

    def run(*args, check=True, capture=False):
        return subprocess.run(
            [bazel, f"--output_base={output_base}", *args],
            cwd=workspace, check=check, capture_output=capture, text=True,
        )

    local = workspace / binary.name
    shutil.copy2(binary, local)
    shutil.copy(RULES / ".bazelversion", workspace)
    (workspace / "BUILD.bazel").write_text(f'exports_files(["{local.name}"])\n')
    resolver_auth = credential_helper(workspace, "resolver")
    downloader_auth = credential_helper(workspace, "downloader")
    registry = f"http://127.0.0.1:{server.server_port}"
    # A different helper for each client lets the server verify both stages.
    flags = [
        f"--repo_env=RULES_KOTLIN_DEPENDENCIES_CREDENTIAL_HELPER=127.0.0.1={resolver_auth}",
        f"--credential_helper=127.0.0.1={downloader_auth}",
    ]

    def configure(dependencies, fetch_sources, include_resolver=True, repositories=None, local_overrides=None):
        if repositories is None:
            repositories = [registry]
        if local_overrides is None:
            local_overrides = {
                host: f"//:{local.name}"
                for host in ("macos-arm64", "macos-x64", "linux-arm64", "linux-x64", "windows-x64")
            }
        resolver_tag = f'kmp.resolver(local = {json.dumps(local_overrides)})\n' if include_resolver else ""
        (workspace / "MODULE.bazel").write_text(
            'module(name = "test_consumer")\n'
            'bazel_dep(name = "rules_kotlin_dependencies", version = "0.5.0")\n'
            f'local_path_override(module_name = "rules_kotlin_dependencies", path = {json.dumps(RULES.as_posix())})\n'
            'kmp = use_extension("@rules_kotlin_dependencies//rules:extensions.bzl", "kmp")\n'
            f'{resolver_tag}'
            f'kmp.install(name = "testing", dependencies = {json.dumps(dependencies)}, platforms = ["jvm"], '
            f'repositories = {json.dumps(repositories)}, fetch_sources = {fetch_sources})\n'
            'use_repo(kmp, "testing_jvm")\n'
        )

    def assert_built(jar):
        files = run("cquery", *flags, "--output=files", TARGET, capture=True).stdout.splitlines()
        [downloaded] = [file for file in files if file.endswith(".jar")]
        execroot = Path(run("info", "execution_root", capture=True).stdout.strip())
        assert (execroot / downloaded).read_bytes() == jar.read_bytes(), "Bazel served stale JAR contents"

    configure([], False, include_resolver=False)
    server.requests.clear()
    run("query", *flags, "@testing_jvm//:all")
    assert not server.requests, f"Empty dependencies contacted Maven: {server.requests}"

    configure(["example:library:1"], False, repositories=[])
    result = run("query", *flags, "@testing_jvm//:all", check=False, capture=True)
    assert result.returncode and "resolves dependencies but declares no repository" in result.stderr, result.stderr

    configure(
        ["example:library:1"],
        False,
        local_overrides={"unsupported-host": f"//:{local.name}"},
    )
    result = run("query", *flags, "@testing_jvm//:all", check=False, capture=True)
    assert result.returncode and "unsupported host" in result.stderr, result.stderr

    coordinates = ["example:library:1"]
    jar = publish(repository, "library", workspace.parent.name)
    configure(coordinates, False)
    try:
        run("build", *flags, TARGET)
        assert_built(jar)
        jar_path = "/example/library/1/library-1.jar"
        assert ("Bearer resolver", "GET", jar_path) in server.requests, server.requests
        assert ("Bearer downloader", "GET", jar_path) in server.requests, server.requests

        # A new fact, in the same output base, must see a republished coordinate.
        jar = publish(repository, "library", f"{workspace.parent.name}-republished")
        publish(repository, "another", "second dependency")
        coordinates.append("example:another:1")
        configure(coordinates, False)
        run("build", *flags, TARGET)
        assert_built(jar)

        # Force extension evaluation after expunge but keep exactly the same resolution key.
        run("clean", "--expunge")
        server.requests.clear()
        configure(coordinates, True)
        run("query", *flags, "--lockfile_mode=error", "--repository_disable_download", TARGET)
        assert not server.requests, f"Locked build contacted Maven: {server.requests}"

        lockfile = workspace / "MODULE.bazel.lock"
        locked = lockfile.read_bytes()
        configure(list(reversed(coordinates)), True)
        result = run("query", *flags, "--lockfile_mode=error", TARGET, check=False, capture=True)
        assert result.returncode and "has changed its facts" in result.stderr, result.stderr
        assert lockfile.read_bytes() == locked, "A strict-mode miss modified the lockfile"
        configure(coordinates, True)

        # A replacement executable at the same label must invalidate the extension.
        local.write_bytes(b"invalid test resolver")
        result = run("query", *flags, TARGET, check=False, capture=True)
        assert result.returncode and "resolver" in result.stderr.lower(), result.stderr
        assert "resolve_fresh" in result.stderr, result.stderr
    finally:
        run("shutdown", check=False)


def main():
    binary = Path(sys.argv[1]) if len(sys.argv) > 1 else RULES / "examples/jvm/resolver-local"
    if not binary.is_file():
        sys.exit(f"Build and stage the local resolver first: {binary}")
    with TemporaryDirectory(prefix="kmp-facts-") as temporary:
        workspace = Path(temporary) / "workspace"
        repository = Path(temporary) / "repository"
        workspace.mkdir()
        repository.mkdir()
        with ThreadingHTTPServer(("127.0.0.1", 0), partial(MavenRepository, directory=repository)) as server:
            server.requests = []
            thread = Thread(target=server.serve_forever)
            thread.start()
            try:
                exercise(workspace, repository, server, binary)
            finally:
                server.shutdown()
                thread.join()


if __name__ == "__main__":
    main()
