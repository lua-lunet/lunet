$ErrorActionPreference = 'Stop'

$script:StepHandlers = [ordered]@{
    'resolve-xmake-version' = 'Resolve-WorkflowXmakeVersion'
    'record-platform-image' = 'Set-WorkflowPlatformImage'
    'stage-xmake-installation' = 'Copy-WorkflowXmakeInstallation'
    'validate-xmake-installation' = 'Test-WorkflowXmakeInstallation'
    'install-luals' = 'Install-WorkflowLuaLS'
    'activate-luals' = 'Add-WorkflowLuaLSPath'
    'prepare-windows-lua-qa' = 'Set-WorkflowWindowsLuaQA'
    'locate-xmake-package-cache' = 'Resolve-WorkflowXmakePackagePath'
    'configure-release' = 'Set-WorkflowReleaseConfiguration'
    'build-release' = 'Build-WorkflowRelease'
    'verify-hardening' = 'Test-WorkflowHardening'
    'build-rust-extensions' = 'Build-WorkflowRustExtensions'
    'test-rust-extensions' = 'Test-WorkflowRustExtensions'
    'build-crypto' = 'Build-WorkflowCrypto'
    'test-crypto' = 'Test-WorkflowCrypto'
    'verify-crypto-artifact' = 'Test-WorkflowCryptoArtifact'
    'build-paxe' = 'Build-WorkflowPaxe'
    'test-paxe' = 'Test-WorkflowPaxe'
    'verify-paxe-artifact' = 'Test-WorkflowPaxeArtifact'
    'verify-rust-artifacts' = 'Test-WorkflowRustArtifacts'
    'test-sdk-lifecycle' = 'Test-WorkflowSdkLifecycle'
    'test-examples' = 'Test-WorkflowExamples'
    'test-sqlite-smoke' = 'Test-WorkflowSqliteSmoke'
    'test-httpc-smoke' = 'Test-WorkflowHttpcSmoke'
    'package-runtime' = 'New-WorkflowRuntimeArchive'
    'package-sdk' = 'New-WorkflowSdkArchive'
    'verify-runtime-archive' = 'Test-WorkflowRuntimeArchive'
    'verify-sdk-archive' = 'Test-WorkflowSdkArchive'
    'run-lua-qa' = 'Test-WorkflowLuaQA'
    'run-socket-stress' = 'Test-WorkflowSocketStress'
    'build-embed-scripts' = 'Build-WorkflowEmbedScripts'
    'build-asan' = 'Build-WorkflowAsan'
    'test-asan' = 'Test-WorkflowAsan'
    'run-fuzz' = 'Start-WorkflowFuzz'
}

function Get-WorkflowStepNames {
    return $script:StepHandlers.Keys
}

function Get-WorkflowStepFunction {
    param(
        [Parameter(Mandatory = $true)][string]$Step
    )

    if (-not $script:StepHandlers.Contains($Step)) {
        throw "Unknown Windows workflow step: $Step"
    }
    return $script:StepHandlers[$Step]
}

function Invoke-WorkflowStep {
    param(
        [Parameter(Mandatory = $true)][string]$Step
    )

    & (Get-WorkflowStepFunction -Step $Step)
}

function Resolve-WorkflowXmakeVersion {
    $version = (Select-String -Path .mise.toml -Pattern '"github:xmake-io/xmake"\s*=\s*"([^"]+)"').Matches.Groups[1].Value
    if (-not $version) { throw "xmake version not found in .mise.toml" }
    "version=$version" >> $env:GITHUB_OUTPUT
}

function Set-WorkflowPlatformImage {
    $version = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion"
    $payload = "$($version.ProductName)|$($version.DisplayVersion)|$($version.CurrentBuild)|$($version.UBR)|$env:PROCESSOR_ARCHITECTURE"
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($payload))).ToLowerInvariant()
    "image=$hash" >> $env:GITHUB_OUTPUT
}

function Copy-WorkflowXmakeInstallation {
    $source = Split-Path (Get-Command xmake.exe).Source
    if (Test-Path .tmp/xmake-install) { Move-Item .tmp/xmake-install .tmp/xmake-install-stale }
    New-Item -ItemType Directory -Force -Path .tmp/xmake-install | Out-Null
    Copy-Item -Recurse -Force (Join-Path $source "*") .tmp/xmake-install
}

function Test-WorkflowXmakeInstallation {
    $actual = (xmake --root --version | Select-String -Pattern 'xmake v([0-9]+\.[0-9]+\.[0-9]+)').Matches.Groups[1].Value
    if ($actual -ne $env:EXPECTED_XMAKE_VERSION) { throw "xmake version mismatch: $actual" }
}

function Install-WorkflowLuaLS {
    New-Item -ItemType Directory -Force -Path .tmp/luals | Out-Null
    Invoke-WebRequest -Uri "https://github.com/LuaLS/lua-language-server/releases/download/3.15.0/$env:LUALS_ASSET" -OutFile .tmp/luals.zip
    Expand-Archive -Path .tmp/luals.zip -DestinationPath .tmp/luals -Force
}

function Add-WorkflowLuaLSPath {
    $lualsBin = Join-Path (Join-Path $env:GITHUB_WORKSPACE ".tmp") "luals"
    $lualsBin = Join-Path $lualsBin "bin"
    "$lualsBin" >> $env:GITHUB_PATH
    & (Join-Path $lualsBin "lua-language-server.exe") --version
    if ($LASTEXITCODE -ne 0) { throw "LuaLS validation failed" }
}

function Set-WorkflowWindowsLuaQA {
    $tools = Join-Path $HOME ".lunet-qa-tools"
    $luajit = Join-Path $HOME ".lunet-qa-luajit"
    $rocks = Join-Path $HOME ".luarocks"
    $vcpkgRoot = $env:VCPKG_ROOT
    $triplet = $env:VCPKG_DEFAULT_TRIPLET
    $installed = Join-Path (Join-Path $vcpkgRoot "installed") $triplet
    $luaBin = Join-Path $luajit "bin"
    $luaLib = Join-Path $luajit "lib"
    $luaInclude = Join-Path $luajit "include"
    $luaExe = Join-Path $luaBin "luajit.exe"
    if ($env:LUA_QA_CACHE_HIT -ne "true") {
        New-Item -ItemType Directory -Force -Path $tools, $luajit, $rocks | Out-Null
        Invoke-WebRequest -Uri "https://luarocks.org/releases/luarocks-3.13.0-windows-64.zip" -OutFile (Join-Path $tools "luarocks.zip")
        Expand-Archive -Path (Join-Path $tools "luarocks.zip") -DestinationPath (Join-Path $tools "luarocks") -Force
        New-Item -ItemType Directory -Force -Path $luaBin, $luaLib, $luaInclude, (Join-Path $luajit "lua") | Out-Null
        Copy-Item (Join-Path (Join-Path (Join-Path (Join-Path $installed "tools") "luajit") "luajit.exe")) $luaBin
        Copy-Item (Join-Path (Join-Path (Join-Path $installed "bin") "lua51.dll")) $luaBin
        Copy-Item (Join-Path (Join-Path (Join-Path $installed "lib") "lua51.lib")) $luaLib
        Copy-Item (Join-Path (Join-Path (Join-Path (Join-Path $installed "include") "luajit") "*")) $luaInclude
        Copy-Item -Recurse (Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $installed "tools") "luajit") "lua") "jit")) (Join-Path $luajit "lua")
        $lockHash = (Get-FileHash contributing/deps/qa-rocks.lock -Algorithm SHA256).Hash.ToLowerInvariant()
        foreach ($line in Get-Content contributing/deps/qa-rocks.lock) {
            if ($line -match '^([^#[:space:]]+)[[:space:]]+([^[:space:]]+)') {
                & (Join-Path $tools "luarocks/luarocks.exe") --lua-version=5.1 install $Matches[1] $Matches[2]
                if ($LASTEXITCODE -ne 0) { throw "luarocks install failed: $line" }
            }
        }
        Set-Content -Path (Join-Path $rocks ".lunet-qa-cache") -Value $lockHash
    }
    $config = @"
rocks_trees = { "$rocks" }
variables = {
    LUA_DIR = "$luajit",
    LUA_BINDIR = "$luaBin",
    LUA_INCDIR = "$luaInclude",
    LUA_LIBDIR = "$luaLib",
    LUA = "$luaExe"
}
"@
    Set-Content -Path (Join-Path $tools "config.lua") -Value $config
    $shimDir = Join-Path $tools "bin"
    New-Item -ItemType Directory -Force -Path $shimDir | Out-Null
    Set-Content -Path (Join-Path $shimDir "lua.bat") -Value "@echo off`r`n`"$luaExe`" %*"
    $luarocks = Join-Path $tools "luarocks/luarocks.exe"
    $env:LUAROCKS_CONFIG = Join-Path $tools "config.lua"
    $luaPath = (& $luarocks --lua-version=5.1 path --lr-path).Trim()
    $luaCpath = (& $luarocks --lua-version=5.1 path --lr-cpath).Trim()
    "LUAROCKS_CONFIG=$env:LUAROCKS_CONFIG" >> $env:GITHUB_ENV
    "LUA_PATH=$luaPath" >> $env:GITHUB_ENV
    "LUA_CPATH=$luaCpath" >> $env:GITHUB_ENV
    "$shimDir" >> $env:GITHUB_PATH
    "$luaBin" >> $env:GITHUB_PATH
    "$rocks\bin" >> $env:GITHUB_PATH
    & $luaExe -e 'require("busted.runner"); require("lfs")'
    if ($LASTEXITCODE -ne 0) { throw "Lua QA rocks failed validation" }
}

function Resolve-WorkflowXmakePackagePath {
    $path = (xmake l -c 'import("core.package.package"); print(package.installdir())').Trim()
    if (-not $path) { throw "xmake returned an empty package cache path" }
    "path=$path" >> $env:GITHUB_OUTPUT
    $repositories = Join-Path $HOME ".xmake/repositories"
    New-Item -ItemType Directory -Force -Path $repositories | Out-Null
    "repositories=$repositories" >> $env:GITHUB_OUTPUT
}

function Set-WorkflowReleaseConfiguration {
    "VCPKG_ROOT=$env:GITHUB_WORKSPACE/vcpkg" >> $env:GITHUB_ENV
    "VCPKG_DEFAULT_TRIPLET=x64-windows" >> $env:GITHUB_ENV
    "CL=/MP" >> $env:GITHUB_ENV
    "CI=true" >> $env:GITHUB_ENV
    "$env:GITHUB_WORKSPACE/vcpkg/installed/x64-windows/bin" >> $env:GITHUB_PATH
    xmake f -m release -o build/release --lunet_trace=n --lunet_verbose_trace=n -y
    if ($LASTEXITCODE -ne 0) { throw "release configure failed" }
    $show = xmake show -t lunet-bin | Out-String
    if ($show -match 'vcpkg::') { throw "Windows dependency wiring fell back to a vcpkg:: package" }
    foreach ($marker in @('installed[\\/]x64-windows[\\/]include', 'lua51', 'uv', 'libz')) {
        if ($show -notmatch $marker) { throw "Windows target metadata is missing: $marker" }
    }
}

function Build-WorkflowRelease {
    xmake build
    if ($LASTEXITCODE -ne 0) { throw "xmake build failed" }
    foreach ($target in @("lunet-static", "sdk-api-test", "lunet-sqlite3", "lunet-httpc", "lunet-postgres", "lunet-mysql")) {
        xmake build $target
        if ($LASTEXITCODE -ne 0) { throw "xmake build $target failed" }
    }
}

function Test-WorkflowHardening {
    xmake verify-hardening
    if ($LASTEXITCODE -ne 0) { throw "hardening verification failed" }
}

function Build-WorkflowRustExtensions {
    cargo build --release --manifest-path ext/lnt_shared/Cargo.toml
    if ($LASTEXITCODE -ne 0) { throw "lnt_shared build failed" }
    cargo build --release --manifest-path ext/jsonic/Cargo.toml
    if ($LASTEXITCODE -ne 0) { throw "jsonic build failed" }
}

function Test-WorkflowRustExtensions {
    cargo test --manifest-path ext/lnt_shared/Cargo.toml
    if ($LASTEXITCODE -ne 0) { throw "lnt_shared tests failed" }
    cargo test --manifest-path ext/jsonic/Cargo.toml
    if ($LASTEXITCODE -ne 0) { throw "jsonic tests failed" }
}

function Build-WorkflowCrypto {
    cargo build --release --offline --locked
    if ($LASTEXITCODE -ne 0) { throw "crypto build failed" }
}

function Test-WorkflowCrypto {
    $env:PATH = "$env:VCPKG_ROOT\installed\$env:VCPKG_DEFAULT_TRIPLET\bin;$env:PATH"
    cargo test --offline --locked
    if ($LASTEXITCODE -ne 0) { throw "crypto tests failed" }
}

function Test-WorkflowCryptoArtifact {
    if (-not (Test-Path ext/crypto/target/release/lunet_crypto.dll)) { throw "missing crypto cdylib" }
}

function Build-WorkflowPaxe {
    cargo build --release --locked
    if ($LASTEXITCODE -ne 0) { throw "PAXE build failed" }
}

function Test-WorkflowPaxe {
    cargo test --locked
    if ($LASTEXITCODE -ne 0) { throw "PAXE tests failed" }
}

function Test-WorkflowPaxeArtifact {
    if (-not (Test-Path ext/paxe/target/release/lunet_paxe.dll)) { throw "missing PAXE cdylib" }
}

function Test-WorkflowRustArtifacts {
    foreach ($path in @("ext/lnt_shared/target/release/lnt_shared.dll", "ext/jsonic/target/release/lunet_jsonic.dll")) {
        if (-not (Test-Path $path)) { throw "missing artefact: $path" }
    }
}

function Test-WorkflowSdkLifecycle {
    $test = Get-ChildItem -Path build/release -Recurse -Filter "sdk-api-test.exe" | Select-Object -First 1
    if (-not $test) { throw "sdk-api-test.exe not found" }
    & $test.FullName
    if ($LASTEXITCODE -ne 0) { throw "sdk-api-test failed" }
}

function Test-WorkflowExamples {
    $lunet = Get-ChildItem -Path build/release -Recurse -Filter "lunet-run.exe" | Select-Object -First 1
    if (-not $lunet) { throw "lunet-run.exe not found" }
    & $lunet.FullName test/ci_examples_compile.lua
    if ($LASTEXITCODE -ne 0) { throw "examples compile check failed" }
}

function Test-WorkflowSqliteSmoke {
    $lunet = Get-ChildItem -Path build/release -Recurse -Filter "lunet-run.exe" | Select-Object -First 1
    if (-not $lunet) { throw "lunet-run.exe not found" }
    & $lunet.FullName examples/03_db_sqlite3.lua
    if ($LASTEXITCODE -ne 0) { throw "SQLite3 smoke failed" }
}

function Test-WorkflowHttpcSmoke {
    $lunet = Get-ChildItem -Path build/release -Recurse -Filter "lunet-run.exe" | Select-Object -First 1
    if (-not $lunet) { throw "lunet-run.exe not found" }
    & $lunet.FullName test/smoke_httpc_head.lua
    if ($LASTEXITCODE -ne 0) { throw "httpc smoke failed" }
}

function New-WorkflowRuntimeArchive {
    $dist = Join-Path $env:RUNNER_TEMP ("lunet-dist-" + $env:GITHUB_RUN_ID + "-" + $env:GITHUB_RUN_ATTEMPT)
    New-Item -ItemType Directory -Path (Join-Path $dist "lunet") -Force | Out-Null
    Copy-Item (Get-ChildItem -Path build/release -Recurse -Filter lunet-run.exe | Select-Object -First 1).FullName (Join-Path $dist "lunet-run.exe")
    Copy-Item (Get-ChildItem -Path build/release -Recurse -Filter lunet.dll | Select-Object -First 1).FullName (Join-Path $dist "lunet.dll")
    Get-ChildItem -Path build/release -Recurse -Filter *.dll | Where-Object { $_.FullName -match '\\lunet\\' } | ForEach-Object { Copy-Item $_.FullName (Join-Path $dist "lunet") }
    Copy-Item ext\lnt_shared\lnt_shared.lua (Join-Path $dist "lunet")
    Copy-Item ext\lnt_shared\target\release\lnt_shared.dll (Join-Path $dist "lunet")
    Copy-Item ext\jsonic\jsonic.lua, ext\jsonic\dkjson-encode-v2.10.lua (Join-Path $dist "lunet")
    Copy-Item ext\jsonic\target\release\lunet_jsonic.dll (Join-Path $dist "lunet")
    Copy-Item ext\paxe\paxe.lua (Join-Path $dist "lunet")
    Copy-Item ext\paxe\target\release\lunet_paxe.dll (Join-Path $dist "lunet")
    Copy-Item ext\crypto\target\release\lunet_crypto.dll (Join-Path $dist "lunet")
    Copy-Item ext\sqlite3\sqlite3.lua (Join-Path $dist "lunet")
    Copy-Item ext\http\http.lua, ext\http\http_context.lua, ext\http\http_caps.lua (Join-Path $dist "lunet")
    Copy-Item ext\http\router.lua (Join-Path $dist "lunet\http_router.lua")
    Copy-Item ext\security\security.lua (Join-Path $dist "lunet")
    Copy-Item ext\postgres\postgres_tx.lua, ext\mysql\mysql_tx.lua (Join-Path $dist "lunet")
    $DocExcludes = @("CONTRIBUTING-INTERNALS.md", "CONTRIBUTING-INTERNALS-CN.md", "BADGES.md", "BADGES-CN.md", "EASY_MEMORY_REPORT.md", "EASY_MEMORY_REPORT-CN.md", "WORKFLOW.md", "WORKFLOW-CN.md", "XMAKE_INTEGRATION.md", "XMAKE_INTEGRATION-CN.md", "index.md", "index-CN.md", "SUMMARY.md")
    Get-ChildItem -Path docs -Filter *.md | Where-Object { $DocExcludes -notcontains $_.Name } | ForEach-Object { Copy-Item $_.FullName $dist }
    Copy-Item -Recurse types (Join-Path $dist "types")
    Copy-WorkflowRuntimeDependencies $dist
    Compress-Archive -Path (Join-Path $dist "*") -DestinationPath $env:RUNTIME_ARCHIVE -Force
}

# Runs dumpbin /dependents over the shipped binaries and recursively copies
# every non-system DLL they import from vcpkg or the MSVC redistributable
# into the archive root, so the archive boots without build-machine PATH
# entries. A dependency that cannot be resolved from either the package
# tree or the toolchain fails packaging instead of shipping a broken archive.
function Copy-WorkflowRuntimeDependencies {
    param(
        [Parameter(Mandatory = $true)][string]$Destination
    )
    $root = $env:VCPKG_ROOT
    $triplet = $env:VCPKG_DEFAULT_TRIPLET
    if (-not $root -or -not $triplet) { throw "VCPKG_ROOT/VCPKG_DEFAULT_TRIPLET are not set" }
    $bin = Join-Path (Join-Path $root "installed") (Join-Path $triplet "bin")
    if (-not (Test-Path $bin)) { throw "vcpkg bin directory missing: $bin" }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    $vsPath = & $vswhere -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -latest -property installationPath
    if (-not $vsPath) {
        $vsPath = & $vswhere -products * -latest -property installationPath
    }
    if (-not $vsPath) { throw "Visual Studio installation not found" }
    $dumpbin = Get-ChildItem -Path (Join-Path $vsPath "VC\Tools\MSVC") -Recurse -Filter "dumpbin.exe" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match 'Hostx64\\x64' } | Select-Object -First 1
    if (-not $dumpbin) { throw "dumpbin.exe (Hostx64/x64) not found under $vsPath" }
    $systemDlls = @(
        "kernel32", "user32", "gdi32", "shell32", "advapi32", "ole32", "oleaut32",
        "ws2_32", "iphlpapi", "userenv", "psapi", "crypt32", "secur32", "dbghelp",
        "ntdll", "msvcrt", "ucrtbase", "bcrypt", "ncrypt", "comdlg32", "shlwapi",
        "winmm", "version", "normaliz", "imm32", "setupapi", "rpcrt4", "wldap32"
    )
    $redistRoots = @(Get-ChildItem -Path (Join-Path $vsPath "VC\Redist\MSVC") -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending |
        ForEach-Object { Join-Path $_.FullName "x64\Microsoft.VC143.CRT" } |
        Where-Object { Test-Path $_ })
    $queue = [System.Collections.Generic.Queue[string]]::new()
    $seenFiles = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $copied = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($file in (Get-ChildItem -Path $Destination -Recurse -Include *.dll, *.exe | ForEach-Object { $_.FullName })) {
        $queue.Enqueue($file)
    }
    while ($queue.Count -gt 0) {
        $file = $queue.Dequeue()
        if (-not $seenFiles.Add($file)) { continue }
        $out = & $dumpbin.FullName /dependents $file | Out-String
        foreach ($match in [regex]::Matches($out, '(?m)^\s+(\S+\.dll)\s*$', 'IgnoreCase')) {
            $name = $match.Groups[1].Value
            if ($name -like 'api-ms-win-*') { continue }
            $stem = $name -replace '\.dll$', ''
            if ($systemDlls -contains $stem) { continue }
            $source = Join-Path $bin $name
            if (-not (Test-Path $source) -and $name -match '^(msvcp|vcruntime).*\.dll$') {
                foreach ($redist in $redistRoots) {
                    $candidate = Join-Path $redist $name
                    if (Test-Path $candidate) { $source = $candidate; break }
                }
            }
            if (-not (Test-Path $source)) {
                $systemCandidate = Join-Path "$env:SystemRoot\System32" $name
                if (Test-Path $systemCandidate) { continue }
                throw "runtime dependency missing from vcpkg/MSVC redist: $name"
            }
            $destinationFile = Join-Path $Destination $name
            if (-not (Test-Path $destinationFile)) {
                Copy-Item $source $destinationFile
                [void]$copied.Add($name)
                $queue.Enqueue($destinationFile)
            }
        }
    }
    Write-Host "runtime dependency closure: $($copied.Count) DLLs copied"
}

function New-WorkflowSdkArchive {
    $sdk = Join-Path $env:RUNNER_TEMP ("lunet-sdk-" + $env:GITHUB_RUN_ID + "-" + $env:GITHUB_RUN_ATTEMPT)
    New-Item -ItemType Directory -Path (Join-Path $sdk "bin"), (Join-Path $sdk "examples\sdk_embed\app"), (Join-Path $sdk "include"), (Join-Path $sdk "lib") -Force | Out-Null
    Copy-Item (Get-ChildItem -Path build/release -Recurse -Filter lunet-static.lib | Select-Object -First 1).FullName (Join-Path $sdk "lib\lunet-static.lib")
    Copy-Item include\lunet.h, include\lunet_exports.h (Join-Path $sdk "include")
    Copy-Item bin\generate_embed_scripts.lua (Join-Path $sdk "bin")
    Copy-Item examples\sdk_embed\main.c (Join-Path $sdk "examples\sdk_embed")
    Copy-Item examples\sdk_embed\app\main.lua (Join-Path $sdk "examples\sdk_embed\app")
    Copy-Item docs\EMBEDDING.md (Join-Path $sdk "README.md")
    Copy-Item docs\EMBEDDING-CN.md (Join-Path $sdk "README-CN.md")
    Copy-Item LICENSE $sdk
    Compress-Archive -Path (Join-Path $sdk "*") -DestinationPath $env:SDK_ARCHIVE -Force
}

function Test-WorkflowRuntimeArchive {
    $verify = Join-Path $env:RUNNER_TEMP ("lunet-verify-" + $env:GITHUB_RUN_ID + "-" + $env:GITHUB_RUN_ATTEMPT)
    Expand-Archive -Path $env:RUNTIME_ARCHIVE -DestinationPath $verify -Force
    # Standalone proof: scrub the vcpkg bin directory from PATH so the
    # archive boots exactly like an end user's machine. Everything the
    # binaries import must ship inside the archive.
    $env:PATH = (($env:PATH -split ';' | Where-Object { $_ -notmatch 'vcpkg' }) -join ';')
    $required = @(
        "lunet\lnt_shared.lua", "lunet\lnt_shared.dll",
        "lunet\jsonic.lua", "lunet\dkjson-encode-v2.10.lua", "lunet\lunet_jsonic.dll",
        "lunet\paxe.lua", "lunet\lunet_paxe.dll",
        "lunet\security.lua", "lunet\lunet_crypto.dll",
        "lunet\http.lua", "lunet\http_context.lua", "lunet\http_router.lua", "lunet\http_caps.lua",
        "PAXE.md", "PAXE-CN.md", "CRYPTO_SECURITY.md", "CRYPTO_SECURITY-CN.md"
    )
    foreach ($f in $required) { if (-not (Test-Path (Join-Path $verify $f))) { throw "archive is missing $f" } }
    $lua = @'
local dir = debug.getinfo(1, "S").source:match("^@(.+)[/\\][^/\\]+$")
assert(dir and dir ~= "", "cannot determine verify dir")
package.path = dir .. "\\?.lua;" .. package.path
local lnt = require("lunet.lnt_shared")
local store = lnt.store("verify", 256 * 1024)
assert(store:set("k", "v"))
assert(store:get("k") == "v")
local json = require("lunet.jsonic")
local v = json.decode('{"a":1,"s":"ok"}')
assert(v.a == 1 and v.s == "ok")
assert(json.encode({ a = 1 }, { keyorder = { "a" } }) == '{"a":1}')
local paxe = require("lunet.paxe")
assert(paxe.init())
assert(paxe.set_local_id(1))
assert(paxe.keystore_set(2, 0, string.rep("\x42", 32)))
local msg = "archive check"
local frame = assert(paxe.seal(msg, 2, 100))
assert(#frame == #msg + paxe.OVERHEAD_STANDARD)
local s = paxe.stats()
assert(type(s.rx_total) == "number" and type(s.tx_oversize) == "number")
paxe.shutdown()
local security = require("lunet.security")
print("VERIFY OK: packaged Rust extensions and security")
'@
    $luaPath = Join-Path $verify "verify_ext.lua"
    Set-Content -Path $luaPath -Value $lua -Encoding ASCII
    $lunet = Get-ChildItem -Path $verify -Filter "lunet-run.exe" | Select-Object -First 1
    if (-not $lunet) { throw "lunet-run.exe not found in archive" }
    & $lunet.FullName $luaPath
    if ($LASTEXITCODE -ne 0) { throw "verify_ext.lua failed (exit $LASTEXITCODE)" }
}

function Test-WorkflowSdkArchive {
    $verify = Join-Path $env:RUNNER_TEMP ("lunet-sdk-verify-" + $env:GITHUB_RUN_ID + "-" + $env:GITHUB_RUN_ATTEMPT)
    Expand-Archive -Path $env:SDK_ARCHIVE -DestinationPath $verify -Force
    Push-Location $verify
    try {
        New-Item -ItemType Directory generated | Out-Null
        $env:LUNET_EMBED_SOURCE = "examples\sdk_embed\app"
        $env:LUNET_EMBED_OUTPUT = "generated\lunet_embed_scripts_blob.h"
        $env:LUNET_EMBED_PROJECT_ROOT = $verify
        xmake lua bin\generate_embed_scripts.lua
        if ($LASTEXITCODE -ne 0) { throw "SDK blob generation failed" }
        $vsInstall = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if (-not $vsInstall) { throw "Visual Studio installation not found" }
        $vcvars = Join-Path $vsInstall "VC\Auxiliary\Build\vcvarsall.bat"
        $clCmd = '"' + $vcvars + '" x64 && cl /nologo /std:c11 /MD /I include /I generated /I "' + $env:VCPKG_ROOT + '\installed\x64-windows\include" examples\sdk_embed\main.c lib\lunet-static.lib /link /LIBPATH:"' + $env:VCPKG_ROOT + '\installed\x64-windows\lib" lua51.lib uv.lib libz.lib Synchronization.lib ws2_32.lib iphlpapi.lib userenv.lib psapi.lib advapi32.lib user32.lib shell32.lib ole32.lib dbghelp.lib /OUT:sdk-embedded-app.exe'
        $result = cmd /c $clCmd
        if ($LASTEXITCODE -ne 0) { throw "SDK example compile failed (exit $LASTEXITCODE)" }
        $env:PATH = "$env:VCPKG_ROOT\installed\x64-windows\bin;$env:PATH"
        & .\sdk-embedded-app.exe
        if ($LASTEXITCODE -ne 0) { throw "SDK example execution failed (exit $LASTEXITCODE)" }
    } finally {
        Pop-Location
    }
}

function Test-WorkflowLuaQA {
    $env:LUNET_BUILD_DIR = "build/release"
    xmake lint
    if ($LASTEXITCODE -ne 0) { throw "xmake lint failed" }
    xmake check
    if ($LASTEXITCODE -ne 0) { throw "xmake check failed" }
    xmake test
    if ($LASTEXITCODE -ne 0) { throw "xmake test failed" }
}

function Test-WorkflowSocketStress {
    $env:LUNET_BUILD_DIR = "build/stress"
    xmake stress
    if ($LASTEXITCODE -ne 0) { throw "socket regression suite failed" }
}

function Build-WorkflowEmbedScripts {
    xmake f -c -m release -o build/embed --lunet_embed_scripts=y --lunet_embed_scripts_dir=examples -y
    if ($LASTEXITCODE -ne 0) { throw "embed configure failed" }
    xmake build lunet-bin
    if ($LASTEXITCODE -ne 0) { throw "embed build failed" }
    if (-not (Test-Path .tmp/generated/lunet_embed_scripts_blob.h)) { throw "embedded script header missing" }
}

function Build-WorkflowAsan {
    xmake f -c -m debug -o build/asan --lunet_trace=y --lunet_verbose_trace=n --asan=y --easy_memory=y -y
    if ($LASTEXITCODE -ne 0) { throw "ASan configure failed" }
    foreach ($target in @("lunet-bin", "lunet-sqlite3")) {
        xmake build $target
        if ($LASTEXITCODE -ne 0) { throw "xmake build $target failed" }
    }
}

function Test-WorkflowAsan {
    $vsPath = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -property installationPath 2>$null
    if ($vsPath) {
        $asanDirs = Get-ChildItem -Path "$vsPath\VC\Tools\MSVC" -Recurse -Filter "clang_rt.asan_dynamic-x86_64.dll" -ErrorAction SilentlyContinue | ForEach-Object { $_.DirectoryName } | Select-Object -Unique
        foreach ($dir in $asanDirs) { $env:PATH = "$dir;$env:PATH" }
    }
    $lunet = Get-ChildItem -Path build/asan -Recurse -Filter "lunet-run.exe" | Select-Object -First 1
    if (-not $lunet) { throw "lunet-run.exe not found" }
    $env:LIGHT_DB_STRESS_OPS = "20"
    & $lunet.FullName test/ci_easy_memory_db_stress.lua
    if ($LASTEXITCODE -ne 0) { throw "DB stress failed (exit $LASTEXITCODE)" }
}

function Start-WorkflowFuzz {
    $lunet = Get-ChildItem -Path build/asan -Recurse -Filter "lunet-run.exe" | Select-Object -First 1
    if (-not $lunet) { throw "lunet-run.exe not found" }
    $seed = (Get-Date).ToUniversalTime().ToUnixTimeSeconds() % 4294967295 + 1
    $env:LUNET_FUZZ_SEED = "$seed"
    $env:LUNET_FUZZ_BUDGET = "50000"
    $env:ASAN_OPTIONS = "detect_leaks=0"
    & $lunet.FullName bin/fuzz-nightly.lua
    if ($LASTEXITCODE -ne 0) { throw "fuzz failed (exit $LASTEXITCODE)" }
}

Export-ModuleMember -Function @(
    'Invoke-WorkflowStep',
    'Get-WorkflowStepNames',
    'Get-WorkflowStepFunction',
    'Resolve-WorkflowXmakeVersion',
    'Set-WorkflowPlatformImage',
    'Copy-WorkflowXmakeInstallation',
    'Test-WorkflowXmakeInstallation',
    'Install-WorkflowLuaLS',
    'Add-WorkflowLuaLSPath',
    'Set-WorkflowWindowsLuaQA',
    'Resolve-WorkflowXmakePackagePath',
    'Set-WorkflowReleaseConfiguration',
    'Build-WorkflowRelease',
    'Test-WorkflowHardening',
    'Build-WorkflowRustExtensions',
    'Test-WorkflowRustExtensions',
    'Build-WorkflowCrypto',
    'Test-WorkflowCrypto',
    'Test-WorkflowCryptoArtifact',
    'Build-WorkflowPaxe',
    'Test-WorkflowPaxe',
    'Test-WorkflowPaxeArtifact',
    'Test-WorkflowRustArtifacts',
    'Test-WorkflowSdkLifecycle',
    'Test-WorkflowExamples',
    'Test-WorkflowSqliteSmoke',
    'Test-WorkflowHttpcSmoke',
    'New-WorkflowRuntimeArchive',
    'Copy-WorkflowRuntimeDependencies',
    'New-WorkflowSdkArchive',
    'Test-WorkflowRuntimeArchive',
    'Test-WorkflowSdkArchive',
    'Test-WorkflowLuaQA',
    'Test-WorkflowSocketStress',
    'Build-WorkflowEmbedScripts',
    'Build-WorkflowAsan',
    'Test-WorkflowAsan',
    'Start-WorkflowFuzz'
)
