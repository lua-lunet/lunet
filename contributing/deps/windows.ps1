param(
    [switch]$RequireWarmBinaryCache,
    [switch]$ValidateOnly
)

$packages = @(
    "libuv:x64-windows",
    "luajit:x64-windows",
    "zlib:x64-windows",
    "sqlite3:x64-windows",
    "libpq[lz4,openssl,zlib]:x64-windows",
    "libmysql:x64-windows",
    "curl:x64-windows",
    "libsodium:x64-windows"
)

$logPath = Join-Path (Get-Location) ".tmp/vcpkg-cache-proof.log"
if (-not $ValidateOnly) {
    New-Item -ItemType Directory -Force -Path (Split-Path $logPath) | Out-Null
    Set-Content -Path $logPath -Value "vcpkg install proof"
}

function Invoke-VcpkgWithRetry {
    param(
        [Parameter(Mandatory = $true)][string]$PackageSpec,
        [int]$MaxAttempts = 4
    )

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        Write-Host "Installing $PackageSpec (attempt $attempt/$MaxAttempts)"
        & vcpkg install $PackageSpec 2>&1 | Tee-Object -FilePath $logPath -Append | Write-Host
        if ($LASTEXITCODE -eq 0) {
            return
        }
        if ($attempt -eq $MaxAttempts) {
            throw "vcpkg install failed for $PackageSpec after $MaxAttempts attempts."
        }
        $delay = 5 * $attempt
        Write-Host "Retrying $PackageSpec in $delay seconds..."
        Start-Sleep -Seconds $delay
    }
}

if (-not $ValidateOnly) {
    $elapsed = (Measure-Command {
        foreach ($package in $packages) {
            Invoke-VcpkgWithRetry $package
        }
    }).TotalSeconds

    $installed = & vcpkg list 2>&1 | Tee-Object -FilePath $logPath -Append | Out-String
    foreach ($package in $packages) {
        $name = ($package -split '[:\[]', 2)[0]
        if ($installed -notmatch [regex]::Escape($name)) {
            throw "vcpkg package missing after install: $name"
        }
    }
}

if (-not (Test-Path $logPath)) {
    throw "vcpkg cache proof log missing: $logPath"
}
$restored = @(Select-String -Path $logPath -Pattern 'Restored .* from ').Count
$built = @(Select-String -Path $logPath -Pattern '^\s*Building ').Count
if (-not $ValidateOnly) {
    Write-Host "vcpkg install summary: $restored restored, $built built, $([math]::Round($elapsed, 1))s"
}

if ($RequireWarmBinaryCache) {
    if ($env:VCPKG_CACHE_HIT -ne "true") {
        throw "Warm-cache validation requested, but the workflow did not report an exact cache hit."
    }
    if ($restored -lt $packages.Count) {
        throw "Warm-cache validation expected at least $($packages.Count) restored packages, got $restored."
    }
    if ($built -ne 0) {
        throw "Warm-cache validation expected zero package builds, got $built."
    }
}
