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

function Invoke-VcpkgWithRetry {
    param(
        [Parameter(Mandatory = $true)][string]$PackageSpec,
        [int]$MaxAttempts = 4
    )

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        Write-Host "Installing $PackageSpec (attempt $attempt/$MaxAttempts)"
        & vcpkg install $PackageSpec | Write-Host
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

$elapsed = (Measure-Command {
    foreach ($package in $packages) {
        Invoke-VcpkgWithRetry $package
    }
}).TotalSeconds

$installed = & vcpkg list | Out-String
foreach ($package in $packages) {
    $name = ($package -split '[:\[]', 2)[0]
    if ($installed -notmatch [regex]::Escape($name)) {
        throw "vcpkg package missing after install: $name"
    }
}

Write-Host "vcpkg install summary: $([math]::Round($elapsed, 1))s"
