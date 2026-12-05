#!/usr/bin/env python3
"""CI orchestration helpers for the unified build workflow."""

from __future__ import annotations

import hashlib
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
DOC_FILES = {
    "book.toml",
    ".github/workflows/pages.yml",
    "tooling/lib/check_docs_links.tl",
    "tooling/lib/docs_artifacts.tl",
    "tooling/lib/mdbook_mathblock.tl",
    "tooling/lib/docs_tooling_spec.tl",
    "bin/check_docs_links.lua",
    "bin/docs_artifacts.lua",
    "bin/mdbook_mathblock.lua",
    "spec/docs_tooling_spec.lua",
}
DOC_EXCLUDES = {
    "CONTRIBUTING-INTERNALS.md",
    "CONTRIBUTING-INTERNALS-CN.md",
    "BADGES.md",
    "BADGES-CN.md",
    "EASY_MEMORY_REPORT.md",
    "EASY_MEMORY_REPORT-CN.md",
    "WORKFLOW.md",
    "WORKFLOW-CN.md",
    "XMAKE_INTEGRATION.md",
    "XMAKE_INTEGRATION-CN.md",
    "index.md",
    "index-CN.md",
    "SUMMARY.md",
}


def run(*args: str, cwd: Path = ROOT, env: dict[str, str] | None = None,
        check: bool = True, timeout: int | None = None,
        capture: bool = False) -> subprocess.CompletedProcess[str]:
    print("+ " + shlex.join(str(arg) for arg in args), flush=True)
    return subprocess.run(
        [str(arg) for arg in args], cwd=cwd, env=env, check=check, timeout=timeout,
        text=True, stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.STDOUT if capture else None,
    )


def output(name: str, value: str) -> None:
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(f"{name}={value}\n")


def github_env(name: str, value: str) -> None:
    path = os.environ.get("GITHUB_ENV")
    if path:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(f"{name}={value}\n")


def github_path(value: str) -> None:
    path = os.environ.get("GITHUB_PATH")
    if path:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(f"{value}\n")


def move_aside(path: Path) -> None:
    if path.exists():
        destination = path.with_name(path.name + "-stale-" + str(int(time.time())))
        path.rename(destination)


def platform_id() -> str:
    if sys.platform.startswith("linux"):
        payload = Path("/etc/os-release").read_bytes() + os.uname().machine.encode()
    elif sys.platform == "darwin":
        payload = run("sw_vers", capture=True).stdout.encode() + os.uname().machine.encode()
    else:
        raise SystemExit(f"unsupported platform: {sys.platform}")
    return hashlib.sha256(payload).hexdigest()


def detect_changes() -> None:
    requested_host = os.environ.get("REQUESTED_HOST", "")
    repository_host = os.environ.get("REPOSITORY_HOST", "")
    host = requested_host if requested_host and requested_host != "auto" else repository_host or "linux-amd64"
    if host not in {"linux-amd64", "linux-arm64", "macos", "windows"}:
        raise SystemExit(f"invalid full-path host: {host}")
    output("full_path_host", host)

    event = os.environ["GITHUB_EVENT_NAME"]
    ref = os.environ.get("GITHUB_REF", "")
    publishable = False
    release_tag = ""
    release_sha = ""
    docs_only = False

    if event == "push" and ref.startswith("refs/tags/"):
        candidate = ref.removeprefix("refs/tags/")
        if re.fullmatch(r"v\d+\.\d+\.\d+(?:[+-][A-Za-z0-9.-]+)?", candidate):
            publishable = True
            release_tag = candidate
            release_sha = run("git", "rev-parse", f"{candidate}^{{commit}}", capture=True).stdout.strip()
    elif event in {"pull_request", "push"}:
        if event == "pull_request":
            base = os.environ.get("PR_BASE", "")
            head = os.environ.get("PR_HEAD", "")
        else:
            base = os.environ.get("PUSH_BEFORE", "")
            head = os.environ.get("GITHUB_SHA", "")
        if not base or set(base) == {"0"} or run("git", "cat-file", "-e", f"{base}^{{commit}}", check=False).returncode != 0:
            merged = run("git", "merge-base", "origin/main", head, check=False, capture=True)
            base = merged.stdout.strip() if merged.returncode == 0 else ""
        if base:
            changed = run("git", "diff", "--name-only", base, head, capture=True).stdout.splitlines()
            docs_only = all(
                name.startswith("docs/") or name.endswith(".md") or name in DOC_FILES
                for name in changed
            )

    output("docs_only", str(docs_only).lower())
    output("release_tag", release_tag)
    output("release_sha", release_sha)
    output("publishable", str(publishable).lower())


def xmake_version() -> None:
    match = re.search(r'^"github:xmake-io/xmake"\s*=\s*"([^"]+)"', (ROOT / ".mise.toml").read_text(), re.MULTILINE)
    if not match:
        raise SystemExit("xmake version not found in .mise.toml")
    output("version", match.group(1))


def activate_xmake() -> None:
    github_path(str(ROOT / ".tmp/xmake-install/bin"))


def stage_xmake() -> None:
    executable = shutil.which("xmake")
    if not executable:
        raise SystemExit("xmake not found after setup")
    source = Path(executable).resolve().parent.parent
    destination = ROOT / ".tmp/xmake-install"
    move_aside(destination)
    shutil.copytree(source, destination)


def validate_xmake() -> None:
    result = run("xmake", "--root", "--version", capture=True)
    match = re.search(r"xmake v(\d+\.\d+\.\d+)", result.stdout)
    if not match:
        raise SystemExit("could not parse xmake version")
    expected = os.environ["EXPECTED_XMAKE_VERSION"]
    if match.group(1) != expected:
        raise SystemExit(f"xmake version mismatch: {match.group(1)} != {expected}")


def install_luals() -> None:
    destination = ROOT / ".tmp/luals"
    move_aside(destination)
    destination.mkdir(parents=True)
    asset = os.environ["LUALS_ASSET"]
    archive = ROOT / ".tmp/luals.archive"
    url = f"https://github.com/LuaLS/lua-language-server/releases/download/3.15.0/{asset}"
    print(f"Downloading {url}", flush=True)
    with urllib.request.urlopen(url, timeout=120) as response, archive.open("wb") as handle:
        shutil.copyfileobj(response, handle)
    with tarfile.open(archive, "r:*") as bundle:
        bundle.extractall(destination, filter="data")
    if not os.access(destination / "bin/lua-language-server", os.X_OK):
        raise SystemExit("LuaLS installation did not produce an executable")


def activate_luals() -> None:
    github_path(str(ROOT / ".tmp/luals/bin"))
    run(str(ROOT / ".tmp/luals/bin/lua-language-server"), "--version")


def configure_apt() -> None:
    cache = ROOT / ".tmp/apt-cache"
    (cache / "partial").mkdir(parents=True, exist_ok=True)
    config = ROOT / ".tmp/apt.conf"
    config.write_text(f'Dir::Cache::archives "{cache}";\n', encoding="utf-8")
    github_env("APT_CONFIG", str(config))


def install_macos_deps() -> None:
    run("bash", "contributing/deps/macos.sh")
    prefixes = [run("brew", "--prefix", package, capture=True).stdout.strip() for package in ("zlib", "curl", "libpq", "mysql-client")]
    current = os.environ.get("PKG_CONFIG_PATH", "")
    github_env("PKG_CONFIG_PATH", ":".join(prefixes + ([current] if current else [])))


def xmake_package_path() -> None:
    result = run("xmake", "l", "-c", 'import("core.package.package"); print(package.installdir())', capture=True)
    path = result.stdout.strip()
    if not path:
        raise SystemExit("xmake returned an empty package cache path")
    output("path", path)
    repositories = os.path.join(os.path.expanduser("~"), ".xmake", "repositories")
    os.makedirs(repositories, exist_ok=True)
    output("repositories", repositories)


def require_warm_caches() -> None:
    for name in ("XMAKE_CACHE_HIT", "LUA_QA_CACHE_HIT", "LUALS_CACHE_HIT"):
        if os.environ.get(name) != "true":
            raise SystemExit(f"required cache miss: {name}")


def build_release() -> None:
    run("xmake", "f", "-m", "release", "-o", "build/release", "--lunet_trace=n", "--lunet_verbose_trace=n", "-y")
    run("xmake", "build")
    for target in ("lunet-static", "sdk-api-test", "lunet-sqlite3", "lunet-httpc", "lunet-postgres", "lunet-mysql"):
        run("xmake", "build", target)


def find_one(root: Path, name: str) -> Path:
    for match in sorted(root.rglob(name)):
        if ".deps" in match.parts:
            continue
        if match.is_file():
            return match
    raise SystemExit(f"not found under {root}: {name}")


def verify_artifact(name: str) -> None:
    path = ROOT / name
    if not path.is_file():
        raise SystemExit(f"missing artefact: {path}")
    print(f"artefact OK: {path}")


def verify_rust_artifacts() -> None:
    extension = "dll" if os.environ.get("RUNNER_OS") == "Windows" else "dylib" if sys.platform == "darwin" else "so"
    prefix = "" if extension == "dll" else "lib"
    for path in (
        ROOT / f"ext/lnt_shared/target/release/{prefix}lnt_shared.{extension}",
        ROOT / f"ext/jsonic/target/release/{prefix}lunet_jsonic.{extension}",
    ):
        if not path.is_file():
            raise SystemExit(f"missing artefact: {path}")
        print(f"artefact OK: {path}")


def rust_build() -> None:
    run("cargo", "build", "--release", "--manifest-path", "ext/lnt_shared/Cargo.toml")
    run("cargo", "build", "--release", "--manifest-path", "ext/jsonic/Cargo.toml")


def rust_test() -> None:
    run("cargo", "test", "--manifest-path", "ext/lnt_shared/Cargo.toml")
    run("cargo", "test", "--manifest-path", "ext/jsonic/Cargo.toml")


def crypto_build() -> None:
    run("cargo", "build", "--release", "--offline", "--locked", cwd=ROOT / "ext/crypto")


def crypto_test() -> None:
    run("cargo", "test", "--offline", "--locked", cwd=ROOT / "ext/crypto")


def paxe_build() -> None:
    run("cargo", "build", "--release", "--locked", cwd=ROOT / "ext/paxe")


def paxe_test() -> None:
    run("cargo", "test", "--locked", cwd=ROOT / "ext/paxe")


def verify_release_identity() -> None:
    head = run("git", "rev-parse", "HEAD", capture=True).stdout.strip()
    if head != os.environ["LUNET_RELEASE_SHA"]:
        raise SystemExit(f"release identity mismatch: {head}")


def sdk_lifecycle_test() -> None:
    binary = find_one(ROOT / "build/release", "sdk-api-test")
    run(str(binary), timeout=10)


def run_release_lua(script: str) -> None:
    binary = find_one(ROOT / "build/release", "lunet-run")
    run(str(binary), script, timeout=15)


def scratch_dir(prefix: str) -> Path:
    (ROOT / ".tmp").mkdir(exist_ok=True)
    return Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / ".tmp"))


def package_runtime() -> None:
    destination = scratch_dir("lunet-dist-")
    modules = destination / "lunet"
    modules.mkdir()
    release = ROOT / "build/release"
    shutil.copy2(find_one(release, "lunet-run"), destination / "lunet-run")
    shutil.copy2(find_one(release, "lunet.so"), destination / "lunet.so")
    for module in sorted(release.rglob("*.so")):
        if module.parent.name == "lunet":
            shutil.copy2(module, modules / module.name)

    extension = "dylib" if sys.platform == "darwin" else "so"
    shutil.copy2(ROOT / "ext/lnt_shared/lnt_shared.lua", modules)
    shutil.copy2(ROOT / f"ext/lnt_shared/target/release/liblnt_shared.{extension}", modules)
    shutil.copy2(ROOT / "ext/jsonic/jsonic.lua", modules)
    shutil.copy2(ROOT / "ext/jsonic/dkjson-encode-v2.10.lua", modules)
    shutil.copy2(ROOT / f"ext/jsonic/target/release/liblunet_jsonic.{extension}", modules)
    shutil.copy2(ROOT / "ext/paxe/paxe.lua", modules)
    shutil.copy2(ROOT / f"ext/paxe/target/release/liblunet_paxe.{extension}", modules)
    shutil.copy2(ROOT / f"ext/crypto/target/release/liblunet_crypto.{extension}", modules)
    shutil.copy2(ROOT / "ext/sqlite3/sqlite3.lua", modules)
    for name in ("http.lua", "http_context.lua", "http_caps.lua"):
        shutil.copy2(ROOT / "ext/http" / name, modules)
    shutil.copy2(ROOT / "ext/http/router.lua", modules / "http_router.lua")
    shutil.copy2(ROOT / "ext/security/security.lua", modules)
    shutil.copy2(ROOT / "ext/postgres/postgres_tx.lua", modules)
    shutil.copy2(ROOT / "ext/mysql/mysql_tx.lua", modules)
    for document in sorted((ROOT / "docs").glob("*.md")):
        if document.name not in DOC_EXCLUDES:
            shutil.copy2(document, destination / document.name)
    shutil.copytree(ROOT / "types", destination / "types")
    archive = ROOT / os.environ["RUNTIME_ARCHIVE"]
    with tarfile.open(archive, "w:gz") as bundle:
        bundle.add(destination, arcname=".")


def package_sdk() -> None:
    destination = scratch_dir("lunet-sdk-")
    for directory in ("bin", "examples/sdk_embed/app", "include", "lib"):
        (destination / directory).mkdir(parents=True, exist_ok=True)
    shutil.copy2(find_one(ROOT / "build/release", "liblunet-static.a"), destination / "lib/liblunet-static.a")
    shutil.copy2(ROOT / "include/lunet.h", destination / "include")
    shutil.copy2(ROOT / "include/lunet_exports.h", destination / "include")
    shutil.copy2(ROOT / "bin/generate_embed_scripts.lua", destination / "bin")
    shutil.copy2(ROOT / "examples/sdk_embed/main.c", destination / "examples/sdk_embed")
    shutil.copy2(ROOT / "examples/sdk_embed/app/main.lua", destination / "examples/sdk_embed/app")
    shutil.copy2(ROOT / "docs/EMBEDDING.md", destination / "README.md")
    shutil.copy2(ROOT / "docs/EMBEDDING-CN.md", destination / "README-CN.md")
    shutil.copy2(ROOT / "LICENSE", destination)
    archive = ROOT / os.environ["SDK_ARCHIVE"]
    with tarfile.open(archive, "w:gz") as bundle:
        bundle.add(destination, arcname=".")


def verify_runtime() -> None:
    destination = scratch_dir("lunet-verify-")
    with tarfile.open(ROOT / os.environ["RUNTIME_ARCHIVE"], "r:*") as bundle:
        bundle.extractall(destination, filter="data")
    script = destination / "verify_ext.lua"
    script.write_text(f'''package.path = "{destination}/?.lua;" .. package.path
local lnt = require("lunet.lnt_shared")
local store = lnt.store("verify", 256 * 1024)
assert(store:set("k", "v"))
assert(store:get("k") == "v")
local json = require("lunet.jsonic")
local v = json.decode('{{"a":1,"s":"ok"}}')
assert(v.a == 1 and v.s == "ok")
assert(json.encode({{ a = 1 }}, {{ keyorder = {{ "a" }} }}) == '{{"a":1}}')
local paxe = require("lunet.paxe")
assert(paxe.init())
assert(paxe.set_local_id(1))
assert(paxe.keystore_set(2, 0, string.rep("\\x42", 32)))
local msg = "archive check"
local frame = assert(paxe.seal(msg, 2, 100))
assert(#frame == #msg + paxe.OVERHEAD_STANDARD)
local s = paxe.stats()
assert(type(s.rx_total) == "number" and type(s.tx_oversize) == "number")
paxe.shutdown()
local security = require("lunet.security")
local function hex(str) return (str:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
assert(hex(security.sha256("abc")) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
assert(hex(security.hmac_sha256("Hi There", string.rep("\\x0b", 32))) == "198a607eb44bfbc69903a0f1cf2bbdc5ba0aa3f3d9ae3c1c7a3b1696a0b68cf7")
assert(#security.random(32) == 32 and security.random(32) ~= security.random(32))
print("VERIFY OK: packaged Rust extensions and security")
''', encoding="utf-8")
    run(str(destination / "lunet-run"), str(script), timeout=15)
    with tarfile.open(ROOT / os.environ["RUNTIME_ARCHIVE"], "r:*") as bundle:
        names = set(bundle.getnames())
    for name in ("./PAXE.md", "./PAXE-CN.md", "./CRYPTO_SECURITY.md", "./CRYPTO_SECURITY-CN.md"):
        if name not in names:
            raise SystemExit(f"archive missing {name}")


def verify_sdk() -> None:
    destination = scratch_dir("lunet-sdk-verify-")
    with tarfile.open(ROOT / os.environ["SDK_ARCHIVE"], "r:*") as bundle:
        bundle.extractall(destination, filter="data")
    (destination / "generated").mkdir()
    env = os.environ.copy()
    env.update({
        "LUNET_EMBED_SOURCE": "examples/sdk_embed/app",
        "LUNET_EMBED_OUTPUT": "generated/lunet_embed_scripts_blob.h",
        "LUNET_EMBED_PROJECT_ROOT": str(destination),
    })
    run("xmake", "lua", "bin/generate_embed_scripts.lua", cwd=destination, env=env)
    cflags = shlex.split(run("pkg-config", "--cflags", "luajit", "libuv", "zlib", capture=True).stdout)
    libs = shlex.split(run("pkg-config", "--libs", "luajit", "libuv", "zlib", capture=True).stdout)
    run("cc", "-std=c99", "-Iinclude", "-Igenerated", *cflags,
        "examples/sdk_embed/main.c", "lib/liblunet-static.a", *libs,
        "-pthread", "-ldl", "-lm", "-o", "sdk-embedded-app", cwd=destination, timeout=30)
    run(str(destination / "sdk-embedded-app"), cwd=destination, timeout=10)


def lua_qa() -> None:
    env = os.environ.copy()
    env["LUNET_BUILD_DIR"] = "build/release"
    # Local xmake test observed 8.4s with the release tree already built.
    run("xmake", "lint", env=env, timeout=15)
    run("xmake", "check", env=env, timeout=15)
    run("xmake", "test", env=env, timeout=30)


def stress() -> None:
    env = os.environ.copy()
    env["LUNET_BUILD_DIR"] = "build/stress"
    # Warm suite is ~2.5s, but xmake stress may first compile the stress
    # target or warm the runner, which has exceeded 8s on CI. Keep the
    # budget inside the 1-minute workflow step timeout.
    run("xmake", "stress", env=env, timeout=55)


def embed() -> None:
    run("xmake", "f", "-c", "-m", "release", "-o", "build/embed",
        "--lunet_embed_scripts=y", "--lunet_embed_scripts_dir=examples", "-y", timeout=30)
    run("xmake", "build", "lunet-bin", timeout=30)
    if not (ROOT / ".tmp/generated/lunet_embed_scripts_blob.h").is_file():
        raise SystemExit("embedded script header was not generated")


def asan_build() -> None:
    run("xmake", "f", "-c", "-m", "debug", "-o", "build/asan",
        "--lunet_trace=y", "--lunet_verbose_trace=n", "--asan=y", "--easy_memory=y", "-y")
    for target in ("lunet-bin", "lunet-sqlite3", "lunet-mysql", "lunet-postgres"):
        run("xmake", "build", target)


def asan_test() -> None:
    binary = find_one(ROOT / "build/asan", "lunet-run")
    env = os.environ.copy()
    env.update({"ASAN_OPTIONS": "detect_leaks=0", "LIGHT_DB_STRESS_OPS": "20"})
    run(str(binary), "test/ci_easy_memory_db_stress.lua", env=env, timeout=30)
    env["LSAN_OPTIONS"] = "exitcode=23"
    env["LSAN_STRESS_ITERATIONS"] = "10"
    result = run(str(binary), "test/ci_easy_memory_lsan_regression.lua", env=env, check=False, timeout=30, capture=True)
    print(result.stdout, end="")
    if result.returncode == 0:
        print("LSAN: clean")
        return
    if result.returncode != 23:
        raise SystemExit(f"LSAN regression failed with exit code {result.returncode}")
    allocations = re.findall(r"(\d+) allocation", result.stdout)
    if not allocations or int(allocations[-1]) != 4:
        raise SystemExit("LSAN reported an unexpected allocation count")


def fuzz() -> None:
    binary = find_one(ROOT / "build/asan", "lunet-run")
    seed = int(time.time()) % 4294967295 + 1
    print(f"Release fuzz seed: {seed} (replay with LUNET_FUZZ_SEED={seed})")
    env = os.environ.copy()
    env.update({"LUNET_FUZZ_SEED": str(seed), "LUNET_FUZZ_BUDGET": "50000", "ASAN_OPTIONS": "detect_leaks=0"})
    # Observed release fuzz job 2026-12-05: 86s at budget 50000. Cap at
    # 300s; a run beyond that is a hang, not a slower machine.
    run(str(binary), "bin/fuzz-nightly.lua", env=env, timeout=300)


def publish_notes() -> None:
    run("luajit", "bin/generate_release_notes.lua")
    notes = (ROOT / ".tmp/release-notes.md").read_text(encoding="utf-8")
    for heading in ("## Highlights", "## Binaries", "## Quick Start"):
        if heading not in notes.splitlines():
            raise SystemExit(f"release notes missing heading: {heading}")


def stage_assets() -> None:
    tag = os.environ["LUNET_RELEASE_TAG"]
    sha = os.environ["LUNET_RELEASE_SHA"]
    repo = os.environ["GITHUB_REPOSITORY"]
    commands = (
        ("stage-unix", "release-artifacts", "release-staged", ".tmp/release-checksums/unix", tag, "."),
        ("stage-windows", "release-artifacts", "release-staged-windows", ".tmp/release-checksums/windows", tag, "."),
        ("identity", ".", sha, tag),
        ("remote-unix-pre", repo, tag, ".tmp/release-checksums/unix/SHA256SUMS", "release-staged"),
    )
    for arguments in commands:
        run("luajit", "bin/verify_release_assets.lua", *arguments)


def verify_final() -> None:
    tag = os.environ["LUNET_RELEASE_TAG"]
    sha = os.environ["LUNET_RELEASE_SHA"]
    repo = os.environ["GITHUB_REPOSITORY"]
    run("luajit", "bin/verify_release_assets.lua", "identity", ".", sha, tag)
    run("luajit", "bin/verify_release_assets.lua", "remote-final", repo, tag,
        ".tmp/release-checksums/unix/SHA256SUMS", "",
        ".tmp/release-checksums/windows/SHA256SUMS", "release-staged-windows")


def aggregate_gate() -> None:
    if os.environ.get("DETECT") != "success":
        raise SystemExit(f"change detection failed: {os.environ.get('DETECT')}")
    if os.environ.get("DOCS_ONLY") == "true":
        print("Documentation-only change; expensive build jobs skipped.")
        return
    if os.environ.get("BUILD") != "success":
        raise SystemExit(f"build matrix failed: {os.environ.get('BUILD')}")
    publishable = os.environ.get("PUBLISHABLE")
    publish = os.environ.get("PUBLISH")
    if publishable == "true" and publish != "success":
        raise SystemExit(f"tag publish failed: {publish}")
    if publishable != "true" and publish not in {"skipped", "success"}:
        raise SystemExit(f"unexpected publish result: {publish}")


def main() -> None:
    commands = {
        "detect-changes": detect_changes,
        "platform-id": lambda: output("image", platform_id()),
        "xmake-version": xmake_version,
        "activate-xmake": activate_xmake,
        "stage-xmake": stage_xmake,
        "validate-xmake": validate_xmake,
        "install-luals": install_luals,
        "activate-luals": activate_luals,
        "configure-apt": configure_apt,
        "install-macos-deps": install_macos_deps,
        "xmake-package-path": xmake_package_path,
        "require-warm-caches": require_warm_caches,
        "build-release": build_release,
        "verify-artifact": lambda: verify_artifact(os.environ["ARTIFACT"]),
        "verify-rust-artifacts": verify_rust_artifacts,
        "rust-build": rust_build,
        "rust-test": rust_test,
        "crypto-build": crypto_build,
        "crypto-test": crypto_test,
        "paxe-build": paxe_build,
        "paxe-test": paxe_test,
        "verify-release-identity": verify_release_identity,
        "sdk-lifecycle-test": sdk_lifecycle_test,
        "examples-compile": lambda: run_release_lua("test/ci_examples_compile.lua"),
        "sqlite3-smoke": lambda: run_release_lua("examples/03_db_sqlite3.lua"),
        "httpc-smoke": lambda: run_release_lua("test/smoke_httpc_head.lua"),
        "package-runtime": package_runtime,
        "package-sdk": package_sdk,
        "verify-runtime": verify_runtime,
        "verify-sdk": verify_sdk,
        "lua-qa": lua_qa,
        "stress": stress,
        "embed": embed,
        "asan-build": asan_build,
        "asan-test": asan_test,
        "fuzz": fuzz,
        "publish-notes": publish_notes,
        "stage-assets": stage_assets,
        "verify-final": verify_final,
        "aggregate-gate": aggregate_gate,
    }
    if len(sys.argv) != 2 or sys.argv[1] not in commands:
        raise SystemExit("usage: workflow.py <command>")
    commands[sys.argv[1]]()


if __name__ == "__main__":
    main()
