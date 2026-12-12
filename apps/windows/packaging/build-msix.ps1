#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('x64', 'arm64')] [string] $Architecture = 'x64',
    [ValidatePattern('^\d+\.\d+\.\d+\.\d+$')] [string] $Version = '0.1.0.0',
    [string] $Publisher = 'CN=Yohar Life Development',
    [string] $CertificateThumbprint,
    [uri] $InstallerUri,
    [uri] $PackageUri,
    [string] $OutputDirectory
)

$ErrorActionPreference = 'Stop'
if (!$OutputDirectory) { $OutputDirectory = Join-Path $PSScriptRoot '..\..\..\artifacts\windows' }
if (($InstallerUri -or $PackageUri) -and (!$InstallerUri -or !$PackageUri -or !$CertificateThumbprint -or
        $InstallerUri.Scheme -ne 'https' -or $PackageUri.Scheme -ne 'https')) {
    throw 'App Installer output requires two HTTPS URLs and a signing certificate.'
}
$kitPath = Join-Path ([Environment]::GetEnvironmentVariable('ProgramFiles(x86)')) 'Windows Kits\10\bin'
$sdk = Get-ChildItem -LiteralPath $kitPath -Directory |
    Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' -and (Test-Path (Join-Path $_.FullName 'x64\makeappx.exe')) } |
    Sort-Object { [version] $_.Name } -Descending | Select-Object -First 1
if (!$sdk) { throw 'Windows SDK makeappx.exe was not found.' }
$kitTools = Join-Path $sdk.FullName 'x64'
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$output = (Resolve-Path -LiteralPath $OutputDirectory).Path
$stage = Join-Path $output ('package-' + $Architecture + '-' + [guid]::NewGuid().ToString('N'))
$project = Join-Path $PSScriptRoot '..\YoharLife\YoharLife.csproj'
$package = Join-Path $output "YoharLife-$Version-$Architecture.msix"
if (Test-Path -LiteralPath $package) { throw "Package already exists at $package" }
if ($CertificateThumbprint) {
    $cert = Get-Item -LiteralPath ("Cert:\CurrentUser\My\" + $CertificateThumbprint)
    if (!$cert.HasPrivateKey -or $cert.Subject -ne $Publisher) {
        throw 'The certificate must have a private key and match the requested MSIX publisher.'
    }
}

dotnet publish $project -c Release -r "win-$Architecture" -p:Platform=$Architecture -p:MSBuildEnableWorkloadResolver=false --self-contained true -o $stage
if ($LASTEXITCODE -ne 0) { throw 'Application publish failed.' }

$manifest = [xml](Get-Content -LiteralPath (Join-Path $PSScriptRoot 'AppxManifest.xml') -Raw -Encoding UTF8)
$manifest.Package.Identity.Publisher = $Publisher
$manifest.Package.Identity.Version = $Version
$manifest.Package.Identity.ProcessorArchitecture = $Architecture
$manifest.Save((Join-Path $stage 'AppxManifest.xml'))

Add-Type -AssemblyName System.Drawing
$assetFolder = Join-Path $stage 'Assets'
New-Item -ItemType Directory -Force -Path $assetFolder | Out-Null
$iconPath = Join-Path $PSScriptRoot '..\..\macos\Sources\Assets.xcassets\AppIcon.appiconset\AppIcon-256.png'
$icon = [System.Drawing.Image]::FromFile((Resolve-Path -LiteralPath $iconPath).Path)
try {
    foreach ($asset in @{ StoreLogo = 50; Square150 = 150; Square44 = 44 }.GetEnumerator()) {
        $bitmap = [System.Drawing.Bitmap]::new($icon, $asset.Value, $asset.Value)
        try { $bitmap.Save((Join-Path $assetFolder ($asset.Key + '.png')), [System.Drawing.Imaging.ImageFormat]::Png) }
        finally { $bitmap.Dispose() }
    }
} finally { $icon.Dispose() }

& (Join-Path $kitTools 'makeappx.exe') pack /d $stage /p $package | Select-Object -Last 12
if ($LASTEXITCODE -ne 0) { throw 'MSIX packaging failed.' }
if ($CertificateThumbprint) {
    & (Join-Path $kitTools 'signtool.exe') sign /fd SHA256 /sha1 $CertificateThumbprint $package
    if ($LASTEXITCODE -ne 0) { throw 'MSIX signing failed.' }
}
if ($InstallerUri) {
    $installer = [xml]('<AppInstaller xmlns="http://schemas.microsoft.com/appx/appinstaller/2018">' +
        '<MainPackage/><UpdateSettings><OnLaunch HoursBetweenUpdateChecks="24"/>' +
        '<AutomaticBackgroundTask/></UpdateSettings></AppInstaller>')
    $installer.AppInstaller.SetAttribute('Uri', $InstallerUri.AbsoluteUri)
    $installer.AppInstaller.SetAttribute('Version', $Version)
    $main = $installer.AppInstaller.MainPackage
    $main.SetAttribute('Name', 'YoharLife')
    $main.SetAttribute('Publisher', $Publisher)
    $main.SetAttribute('Version', $Version)
    $main.SetAttribute('ProcessorArchitecture', $Architecture)
    $main.SetAttribute('Uri', $PackageUri.AbsoluteUri)
    $installer.Save((Join-Path $output "YoharLife-$Architecture.appinstaller"))
}
Get-FileHash -LiteralPath $package -Algorithm SHA256
