<#
.SYNOPSIS
    Tests for VsixPublisher.psm1. Run: pwsh -File tools/VsixPublisher/VsixPublisher.Tests.ps1
    Exits with 1 when a test fails. Uses no test framework.
    Builds small packages of its own, so it needs no network.
#>
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'VsixPublisher.psm1') -Force
Add-Type -AssemblyName System.IO.Compression.FileSystem

$script:failures = 0

function Test-Case([string] $Name, [scriptblock] $Body) {
    try { & $Body; Write-Host "  ok   $Name" }
    catch { $script:failures++; Write-Host "  FAIL $Name`n       $($_.Exception.Message)" }
}

function Assert-Equal($Expected, $Actual, [string] $What = 'value') {
    if ($Expected -cne $Actual) { throw "Expected $What '$Expected' but was '$Actual'." }
}

function Assert-Throws([scriptblock] $Body, [string] $Fragment) {
    $message = $null
    try { & $Body | Out-Null } catch { $message = $_.Exception.Message }
    if ($null -eq $message) { throw "Expected an error containing '$Fragment'." }
    if (-not $message.Contains($Fragment)) { throw "Expected an error containing '$Fragment' but got '$message'." }
}

function New-TempFolder {
    $path = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
    [void] (New-Item -ItemType Directory -Path $path)
    $path
}

# Any managed assembly will do as a stand-in for Microsoft.Identity.Client; its version is the one to redirect to.
$stand = [System.Linq.Enumerable].Assembly.Location
$standVersion = [System.Reflection.AssemblyName]::GetAssemblyName($stand).Version.ToString()

function New-Config([string] $MsalRedirect) {
    $dependent = if ($MsalRedirect) {
        "<dependentAssembly><assemblyIdentity name=`"Microsoft.Identity.Client`" publicKeyToken=`"0a613f4dd989e8ae`" culture=`"neutral`" /><bindingRedirect oldVersion=`"0.0.0.0-$MsalRedirect`" newVersion=`"$MsalRedirect`" /></dependentAssembly>"
    } else { '' }
    "<?xml version=`"1.0`" encoding=`"utf-8`"?><configuration><runtime><assemblyBinding xmlns=`"urn:schemas-microsoft-com:asm.v1`"><probing privatePath=`"lib\vsixpublisher;lib`" />$dependent</assemblyBinding></runtime></configuration>"
}

# A package laid out like Microsoft.VSSDK.BuildTools: the tool in tools\VSSDK\bin, with a copy of it under lib.
function New-FakePackage([string] $Folder, [string] $MsalRedirect = $standVersion, [switch] $WithoutPublisher) {
    $content = Join-Path $Folder 'content'
    $bin = Join-Path $content 'tools\VSSDK\bin'
    [void] (New-Item -ItemType Directory -Path (Join-Path $bin 'lib') -Force)
    if (-not $WithoutPublisher) {
        Set-Content -LiteralPath (Join-Path $bin 'VsixPublisher.exe') -Value 'exe'
        Set-Content -LiteralPath (Join-Path $bin 'lib\VsixPublisher.exe') -Value 'exe in lib'
        Set-Content -LiteralPath (Join-Path $bin 'VsixPublisher.exe.config') -Value (New-Config $MsalRedirect) -Encoding utf8
    }
    Copy-Item -LiteralPath $stand -Destination (Join-Path $bin 'lib\Microsoft.Identity.Client.dll')
    $package = Join-Path $Folder 'tool.nupkg'
    [System.IO.Compression.ZipFile]::CreateFromDirectory($content, $package)
    $sha = [System.Security.Cryptography.SHA512]::Create()
    $hash = [Convert]::ToBase64String($sha.ComputeHash([IO.File]::ReadAllBytes($package)))
    [pscustomobject]@{ Path = $package; Sha512 = $hash }
}

Write-Host 'Install-VsixPublisher'

Test-Case 'unpacks a package with the pinned hash and returns the tool, not its copy under lib' {
    $root = New-TempFolder
    try {
        $package = New-FakePackage $root
        $exe = Install-VsixPublisher -Destination (Join-Path $root 'tool') -PackagePath $package.Path -Sha512 $package.Sha512
        Assert-Equal (Join-Path $root 'tool\tools\VSSDK\bin\VsixPublisher.exe') $exe 'tool path'
        if (-not (Test-Path -LiteralPath (Join-Path $root 'tool\tools\VSSDK\bin\lib\Microsoft.Identity.Client.dll'))) { throw 'The package was not unpacked.' }
    }
    finally { Remove-Item -LiteralPath $root -Recurse -Force }
}

Test-Case 'refuses a package whose hash is not the pinned one' {
    $root = New-TempFolder
    try {
        $package = New-FakePackage $root
        Assert-Throws { Install-VsixPublisher -Destination (Join-Path $root 'tool') -PackagePath $package.Path -Sha512 'AAAA' } 'not the pinned AAAA'
        if (Test-Path -LiteralPath (Join-Path $root 'tool\tools')) { throw 'Nothing should have been unpacked.' }
    }
    finally { Remove-Item -LiteralPath $root -Recurse -Force }
}

Test-Case 'refuses a tool whose configuration does not redirect Microsoft.Identity.Client' {
    $root = New-TempFolder
    try {
        $package = New-FakePackage $root -MsalRedirect ''
        Assert-Throws { Install-VsixPublisher -Destination (Join-Path $root 'tool') -PackagePath $package.Path -Sha512 $package.Sha512 } 'does not redirect Microsoft.Identity.Client'
    }
    finally { Remove-Item -LiteralPath $root -Recurse -Force }
}

Test-Case 'refuses a tool whose redirect is not the version it ships' {
    $root = New-TempFolder
    try {
        $package = New-FakePackage $root -MsalRedirect '1.2.3.4'
        Assert-Throws { Install-VsixPublisher -Destination (Join-Path $root 'tool') -PackagePath $package.Path -Sha512 $package.Sha512 } "redirects Microsoft.Identity.Client to 1.2.3.4 but the tool ships $standVersion"
    }
    finally { Remove-Item -LiteralPath $root -Recurse -Force }
}

Test-Case 'refuses a package without VsixPublisher.exe and a destination that is not empty' {
    $root = New-TempFolder
    try {
        $empty = New-FakePackage (New-Item -ItemType Directory -Path (Join-Path $root 'e')).FullName -WithoutPublisher
        Assert-Throws { Install-VsixPublisher -Destination (Join-Path $root 'tool1') -PackagePath $empty.Path -Sha512 $empty.Sha512 } 'is not in Microsoft.VSSDK.BuildTools'

        $package = New-FakePackage (New-Item -ItemType Directory -Path (Join-Path $root 'p')).FullName
        [void] (New-Item -ItemType Directory -Path (Join-Path $root 'taken'))
        Set-Content -LiteralPath (Join-Path $root 'taken\file.txt') -Value 'x'
        Assert-Throws { Install-VsixPublisher -Destination (Join-Path $root 'taken') -PackagePath $package.Path -Sha512 $package.Sha512 } 'is not empty'
    }
    finally { Remove-Item -LiteralPath $root -Recurse -Force }
}

if ($script:failures -gt 0) { Write-Host "$($script:failures) test(s) failed."; exit 1 }
Write-Host 'All tests passed.'
