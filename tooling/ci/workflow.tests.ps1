$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$modulePath = Join-Path $root 'tooling/ci/workflow.psm1'
$workflowPath = Join-Path $root '.github/workflows/build.yml'

$tokens = $null
$errors = $null
[System.Management.Automation.Language.Parser]::ParseFile($modulePath, [ref]$tokens, [ref]$errors) > $null
if ($errors.Count -gt 0) {
    throw ($errors | Out-String)
}

Import-Module $modulePath -Force
$steps = @(Get-WorkflowStepNames | Sort-Object)
if ($steps.Count -eq 0) {
    throw 'The workflow module exports no steps.'
}

foreach ($step in $steps) {
    $functionName = Get-WorkflowStepFunction -Step $step
    if (-not (Get-Command $functionName -ErrorAction SilentlyContinue)) {
        throw "Missing exported function for step ${step}: $functionName"
    }
}

Push-Location $root
try {
    $outputPath = Join-Path $root '.tmp/workflow-module-test-output.txt'
    New-Item -ItemType Directory -Force -Path (Split-Path $outputPath) | Out-Null
    [System.IO.File]::WriteAllText($outputPath, '')
    $env:GITHUB_OUTPUT = $outputPath
    Invoke-WorkflowStep resolve-xmake-version
    if ((Get-Content -LiteralPath $outputPath -Raw) -notmatch '^version=\S+\s*$') {
        throw 'The resolve-xmake-version invocation did not write a version output.'
    }

    $env:XMAKE_CACHE_HIT = 'true'
    $env:LUA_QA_CACHE_HIT = 'true'
    $env:LUALS_CACHE_HIT = 'true'
    Invoke-WorkflowStep require-warm-caches
    $env:LUA_QA_CACHE_HIT = 'false'
    $rejectedMiss = $false
    try {
        Invoke-WorkflowStep require-warm-caches
    } catch {
        $rejectedMiss = $true
    }
    if (-not $rejectedMiss) {
        throw 'The require-warm-caches invocation accepted a cache miss.'
    }
} finally {
    Pop-Location
}

$workflow = Get-Content -LiteralPath $workflowPath -Raw
$invocations = [regex]::Matches($workflow, 'Invoke-WorkflowStep\s+([a-z0-9-]+)')
if ($invocations.Count -ne $steps.Count) {
    throw "Expected $($steps.Count) workflow step invocations, found $($invocations.Count)."
}
foreach ($step in $steps) {
    $pattern = 'Invoke-WorkflowStep\s+' + [regex]::Escape($step) + '(?=\s|$)'
    if ([regex]::Matches($workflow, $pattern).Count -ne 1) {
        throw "Expected exactly one invocation for workflow step: $step"
    }
}

$lines = Get-Content -LiteralPath $workflowPath
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -notmatch '^\s*shell:\s*pwsh\s*$') {
        continue
    }

    $runIndex = $i + 1
    while ($runIndex -lt $lines.Count -and $lines[$runIndex] -notmatch '^\s*run:\s*') {
        $runIndex++
    }
    if ($runIndex -ge $lines.Count) {
        throw "PowerShell step has no run block near line $($i + 1)."
    }
    if ($lines[$runIndex] -notmatch '^\s*run:\s*\|\s*$') {
        continue
    }

    $runIndent = ($lines[$runIndex] -replace '^(\s*).*$', '$1').Length
    $contentIndent = $runIndent + 2
    $body = @()
    for ($j = $runIndex + 1; $j -lt $lines.Count; $j++) {
        if ($lines[$j] -match '^\s*$') {
            if ($body.Count -gt 0) { break }
            continue
        }
        if ($lines[$j] -notmatch ("^\s{" + $contentIndent + "}\S")) {
            break
        }
        $body += $lines[$j].Trim()
    }

    if ($body.Count -ne 2) {
        throw "PowerShell block near line $($runIndex + 1) is not a thin module import and invocation."
    }
    if ($body[0] -ne 'Import-Module "$env:GITHUB_WORKSPACE/tooling/ci/workflow.psm1"') {
        throw "Unexpected module import near line $($runIndex + 1): $($body[0])"
    }
    if ($body[1] -notmatch '^Invoke-WorkflowStep\s+[a-z0-9-]+$') {
        throw "Unexpected workflow invocation near line $($runIndex + 1): $($body[1])"
    }
}

Write-Output "Workflow module validation passed: $($steps.Count) steps."
