#requires -Version 5.1
[CmdletBinding()]
param(
    [string] $DotNet = 'dotnet',
    [string] $DataDirectory
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$project = Join-Path $PSScriptRoot 'YoharLife\YoharLife.csproj'
$debugRoot = Join-Path $repo 'artifacts\windows\debug'
$slots = @((Join-Path $debugRoot 'a'), (Join-Path $debugRoot 'b'))
$debugBuildRoots = @(
    $debugRoot
    (Join-Path $PSScriptRoot 'YoharLife\bin\Debug')
    (Join-Path $repo 'artifacts\windows\dpi-debug')
    (Join-Path $repo 'artifacts\windows\mac-parity-current')
    (Join-Path $repo 'artifacts\windows\mac-parity-debug')
    (Join-Path $repo 'artifacts\windows\mac-parity-review')
)

function Get-RepositoryDebugProcesses {
    foreach ($process in Get-Process -Name 'YoharLife' -ErrorAction SilentlyContinue) {
        $path = $process.Path
        if (!$path) { continue }
        foreach ($root in $debugBuildRoots) {
            if ($path.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase)) {
                $process
                break
            }
        }
    }
}

$running = @(Get-RepositoryDebugProcesses)
$output = $null
foreach ($slot in $slots) {
    if (!($running | Where-Object { $_.Path.StartsWith($slot + '\', [StringComparison]::OrdinalIgnoreCase) })) {
        $output = $slot
        break
    }
}
if (!$output) { throw 'Both debug build folders are in use. Close one debug window and retry.' }

$dotnetExe = (Get-Command $DotNet -CommandType Application).Path
& $dotnetExe build $project --configuration Debug --output $output -p:MSBuildEnableWorkloadResolver=false
if ($LASTEXITCODE -ne 0) { throw 'The debug build failed. The previous window is still available.' }

$previous = @(Get-RepositoryDebugProcesses)
if ($previous.Count -gt 0) {
    Write-Host 'Closing the previous debug window. If it has a draft, respond to the app dialog.'
    foreach ($process in $previous) {
        if (!$process.HasExited) { $null = $process.CloseMainWindow() }
    }
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    while ((Get-RepositoryDebugProcesses) -and [DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 200
    }
    if (Get-RepositoryDebugProcesses) {
        throw 'A previous debug window is still open. Finish closing it and rerun the script. No new window was launched.'
    }
}

$start = [Diagnostics.ProcessStartInfo]::new()
$start.FileName = Join-Path $output 'YoharLife.exe'
$start.WorkingDirectory = $output
$start.UseShellExecute = $false
$dotnetRoot = Split-Path -Parent $dotnetExe
$start.EnvironmentVariables['DOTNET_ROOT'] = $dotnetRoot
$start.EnvironmentVariables['DOTNET_ROOT_X64'] = $dotnetRoot
if ($DataDirectory) {
    $start.EnvironmentVariables['YOHAR_LIFE_DATA_DIR'] = [IO.Path]::GetFullPath($DataDirectory)
}
$app = [Diagnostics.Process]::Start($start)
Write-Host "Started Yohar Life debug build (PID $($app.Id))."
