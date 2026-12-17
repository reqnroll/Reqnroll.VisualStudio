<#
.SYNOPSIS
    Installs a pinned VsixPublisher.exe, from the Microsoft.VSSDK.BuildTools NuGet package, for the release job.

.DESCRIPTION
    The VsixPublisher.exe of the GitHub-hosted Windows runner's Visual Studio (18.12.1583) cannot authenticate with
    any token: Microsoft.VisualStudio.Services.Common.dll references Microsoft.Identity.Client 4.85.2.0, the tool
    ships 4.87.0.0, and VsixPublisher.exe.config has 4 binding redirects where 18.11.1098 has 22, none of them for that
    assembly, so the first authentication fails with "VsixPub0031: Could not load file or assembly". The same
    package version of 18.12.1606 has the same configuration. 18.11.1098 redirects the assemblies it ships, and other
    projects publish with it.

    Install-VsixPublisher downloads that package version from nuget.org, checks its SHA-512 against the value pinned
    here (so the tool cannot change without a change to this file), unpacks it, and checks that the configuration
    redirects Microsoft.Identity.Client to the version the package ships. It returns the path of VsixPublisher.exe.

    To move to a newer version, change $script:PinnedVersion and $script:PinnedSha512 (the "packageHash" of the
    version's catalog entry on nuget.org, SHA-512, base64), and run the VsixPublisher check workflow.
#>
Set-StrictMode -Version Latest

$script:PinnedVersion = '18.11.1098'
$script:PinnedSha512 = '4CZs9F2cC/ivuGMDlUOJzQ2FgCK1hhz9RHcAt9GcvNfrv1+BaRRwIfROnQoO1lkn3QBIUqZKE7TYs8dtmVgR7g=='

$script:AsmNamespace = 'urn:schemas-microsoft-com:asm.v1'
$script:MsalName = 'Microsoft.Identity.Client'

function Get-FileSha512([string] $Path) {
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $sha = [System.Security.Cryptography.SHA512]::Create()
        try { return [Convert]::ToBase64String($sha.ComputeHash($stream)) } finally { $sha.Dispose() }
    }
    finally { $stream.Dispose() }
}

# The tool authenticates only when the configuration redirects Microsoft.Identity.Client to the version beside it.
function Assert-MsalRedirect([string] $PublisherPath) {
    $directory = Split-Path -Parent $PublisherPath
    $config = [xml](Get-Content -Raw -LiteralPath "$PublisherPath.config")
    $namespaces = [System.Xml.XmlNamespaceManager]::new($config.NameTable)
    $namespaces.AddNamespace('asm', $script:AsmNamespace)
    $redirect = $config.SelectSingleNode("//asm:dependentAssembly[asm:assemblyIdentity/@name='$script:MsalName']/asm:bindingRedirect", $namespaces)
    if (-not $redirect) { throw "VsixPublisher.exe.config does not redirect $script:MsalName, so the tool cannot authenticate." }

    $msal = Join-Path $directory "lib\$script:MsalName.dll"
    if (-not (Test-Path -LiteralPath $msal)) { throw "$script:MsalName.dll is missing from $directory\lib." }
    $shipped = [System.Reflection.AssemblyName]::GetAssemblyName($msal).Version.ToString()
    if ($redirect.newVersion -ne $shipped) {
        throw "VsixPublisher.exe.config redirects $script:MsalName to $($redirect.newVersion) but the tool ships $shipped."
    }
}

function Install-VsixPublisher {
    <#
    .SYNOPSIS
        Downloads the pinned Microsoft.VSSDK.BuildTools package, verifies it, unpacks it into Destination and returns
        the path of its VsixPublisher.exe.
    .PARAMETER Destination
        An empty or missing folder to unpack into.
    .PARAMETER Version
        The package version. Default: the pinned version.
    .PARAMETER Sha512
        The package's SHA-512, base64. Default: the pinned value.
    .PARAMETER PackagePath
        A package file to use instead of downloading it (the hash is checked all the same).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Destination,
        [string] $Version = $script:PinnedVersion,
        [string] $Sha512 = $script:PinnedSha512,
        [string] $PackagePath
    )

    if ((Test-Path -LiteralPath $Destination) -and (Get-ChildItem -LiteralPath $Destination -Force)) { throw "$Destination is not empty." }
    [void] (New-Item -ItemType Directory -Path $Destination -Force)

    $downloaded = $null
    try {
        if (-not $PackagePath) {
            $id = 'microsoft.vssdk.buildtools'
            $downloaded = Join-Path ([System.IO.Path]::GetTempPath()) "$id.$Version.$([guid]::NewGuid().ToString('N')).nupkg"
            $url = "https://api.nuget.org/v3-flatcontainer/$id/$Version/$id.$Version.nupkg"
            Invoke-WebRequest -Uri $url -OutFile $downloaded -UseBasicParsing
            $PackagePath = $downloaded
        }
        $actual = Get-FileSha512 $PackagePath
        if ($actual -cne $Sha512) { throw "Microsoft.VSSDK.BuildTools $Version has SHA-512 $actual, not the pinned $Sha512." }
        [System.IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path -LiteralPath $PackagePath).Path, $Destination)
    }
    finally { if ($downloaded) { Remove-Item -LiteralPath $downloaded -Force -ErrorAction SilentlyContinue } }

    # The package holds the tool under tools\VSSDK\bin; the lib folder inside it holds copies for other uses.
    $publisher = Get-ChildItem -LiteralPath (Join-Path $Destination 'tools') -Recurse -Filter 'VsixPublisher.exe' |
        Where-Object { (Split-Path -Leaf $_.DirectoryName) -ne 'lib' } | Select-Object -First 1
    if (-not $publisher) { throw "VsixPublisher.exe is not in Microsoft.VSSDK.BuildTools $Version." }
    Assert-MsalRedirect $publisher.FullName
    return $publisher.FullName
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
Export-ModuleMember -Function Install-VsixPublisher
