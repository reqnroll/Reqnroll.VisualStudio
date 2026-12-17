<#
.SYNOPSIS
    Checks that the pinned VsixPublisher.exe (tools/VsixPublisher) can authenticate to the Marketplace and read a
    package, without publishing anything.

.DESCRIPTION
    Installs the pinned tool the way the release job does, then runs it against the Marketplace with a deliberately
    invalid token and a placeholder package. The tool authenticates before it reads the package, so the Marketplace is
    expected to refuse the token ("VS30063: You are not authorized"). That proves the tool loaded what it needs to
    authenticate. What it must not report is "Could not load file or assembly" (VsixPub0031), the fault of the tool
    that comes with Visual Studio on the runner. It then has the tool's own parser read a vsixmanifest, which needs
    files beside the tool. Exits with 1 when an outcome is not the expected one. Needs no secret and changes nothing on
    the Marketplace.

.EXAMPLE
    ./tools/Test-VsixPublisher.ps1
#>
[CmdletBinding()]
param(
    # The publish manifest to pass; the publisher in it is what the invalid token is refused for.
    [string] $PublishManifest = (Join-Path $PSScriptRoot '..\.marketplace\publishManifest.json')
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'VsixPublisher\VsixPublisher.psm1') -Force

$work = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
[void] (New-Item -ItemType Directory -Path $work)
try {
    $publisher = Install-VsixPublisher -Destination (Join-Path $work 'tool')
    Write-Host "VsixPublisher.exe $((Get-Item -LiteralPath $publisher).VersionInfo.FileVersion): $publisher"

    $payload = Join-Path $work 'placeholder.vsix'
    Set-Content -LiteralPath $payload -Value 'not a package'
    $output = (& $publisher publish -payload $payload -publishManifest (Resolve-Path -LiteralPath $PublishManifest).Path -personalAccessToken 'not-a-real-token' 2>&1 | Out-String)
    Write-Host $output.Trim()

    if ($output -match 'Could not load file or assembly') {
        Write-Host "::error::VsixPublisher.exe cannot load an assembly it needs to authenticate."
        exit 1
    }
    if ($output -notmatch 'VS30063') {
        Write-Host "::error::VsixPublisher.exe did not report the Marketplace's refusal of the invalid token (VS30063), so it is not known to authenticate."
        exit 1
    }
    Write-Host 'VsixPublisher.exe authenticated: the Marketplace refused the invalid token, as expected.'

    # The tool reads the package's vsixmanifest only after it has authenticated, so a bad token cannot get this far.
    # Ask the tool's own parser, from the folder the tool runs in, so what it needs beside itself is checked too.
    $manifest = @'
<?xml version="1.0" encoding="utf-8"?>
<PackageManifest Version="2.0.0" xmlns="http://schemas.microsoft.com/developer/vsx-schema/2011">
  <Metadata><Identity Id="Check.Package" Version="1.0.0" Language="en-US" Publisher="Check" /><DisplayName>Check</DisplayName><Description>Check</Description></Metadata>
  <Installation><InstallationTarget Id="Microsoft.VisualStudio.Community" Version="[17.0,)" /></Installation>
  <Assets><Asset Type="Microsoft.VisualStudio.VsPackage" Path="x.pkgdef" /></Assets>
</PackageManifest>
'@
    # The tool finds its libraries through the probing path of its configuration; this process does not read that
    # configuration, so it resolves what the tool asks for from the same folders.
    $toolFolder = Split-Path -Parent $publisher
    $probing = ([xml](Get-Content -Raw -LiteralPath "$publisher.config")).SelectSingleNode("//*[local-name()='probing']").privatePath
    $folders = @($toolFolder) + @($probing -split ';' | Where-Object { $_ } | ForEach-Object { Join-Path $toolFolder $_ })
    $resolver = [ResolveEventHandler] {
        param($sender, $e)
        $name = ([Reflection.AssemblyName]::new($e.Name)).Name
        foreach ($folder in $folders) {
            $candidate = Join-Path $folder "$name.dll"
            if (Test-Path -LiteralPath $candidate) { return [Reflection.Assembly]::LoadFrom($candidate) }
        }
        return $null
    }
    [AppDomain]::CurrentDomain.add_AssemblyResolve($resolver)
    $identity = [Reflection.Assembly]::LoadFrom($publisher).GetType('Microsoft.VisualStudio.Sdk.VsixPublisher.DataContracts.Identity')
    try { [void] $identity.GetMethod('Create').Invoke($null, @($manifest, 'check')) }
    catch {
        $inner = $_.Exception
        while ($inner.InnerException) { $inner = $inner.InnerException }
        Write-Host "::error::VsixPublisher.exe cannot parse a vsixmanifest: $($inner.Message)"
        exit 1
    }
    Write-Host 'VsixPublisher.exe parsed a vsixmanifest.'
}
finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
