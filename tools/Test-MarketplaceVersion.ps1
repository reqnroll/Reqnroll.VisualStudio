<#
.SYNOPSIS
    Checks whether a version of an extension is listed on the Visual Studio Marketplace, waiting for it when asked to.

.DESCRIPTION
    Reads the Marketplace's public extension query API, which lists a version once the Marketplace has
    accepted it. A version just uploaded can take some minutes to appear (the Marketplace scans it first),
    so -TimeoutMinutes keeps asking every 30 seconds until it is listed or the time is up.

    Writes "true" or "false" and, in GitHub Actions, sets the step output `listed` to the same. Exits with 1
    when -Require is given and the version is not listed in time.

    Used by the publish job of ci.yml: before publishing (-TimeoutMinutes 0), so a re-run skips a version
    that is already published, and after publishing (-Require), as the check that the release went live.

.EXAMPLE
    ./tools/Test-MarketplaceVersion.ps1 -ExtensionId Reqnroll.ReqnrollForVisualStudio2022 -Version 2026.1.477

.EXAMPLE
    ./tools/Test-MarketplaceVersion.ps1 -ExtensionId Reqnroll.ReqnrollForVisualStudio2022 -Version 2026.2.500 -TimeoutMinutes 20 -Require
#>
[CmdletBinding()]
param(
    # <publisher>.<extension name>, as in the Marketplace item URL (itemName=...).
    [Parameter(Mandatory)]
    [ValidatePattern('^[A-Za-z0-9-]+\.[A-Za-z0-9-]+$')]
    [string] $ExtensionId,

    [Parameter(Mandatory)]
    [ValidatePattern('^\d+\.\d+\.\d+$')]
    [string] $Version,

    [ValidateRange(0, 120)]
    [int] $TimeoutMinutes = 0,

    [switch] $Require
)

$ErrorActionPreference = 'Stop'

function Get-ListedVersions {
    $body = @{
        filters = @(@{ criteria = @(@{ filterType = 7; value = $ExtensionId }) })
        flags   = 1  # IncludeVersions
    } | ConvertTo-Json -Depth 6
    $response = Invoke-RestMethod -Method Post `
        -Uri 'https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery' `
        -ContentType 'application/json' `
        -Headers @{ Accept = 'application/json;api-version=7.2-preview.1' } `
        -Body $body
    $extensions = @($response.results[0].extensions)
    if ($extensions.Count -eq 0) { throw "The Marketplace has no extension $ExtensionId." }
    @($extensions[0].versions | ForEach-Object { $_.version })
}

$deadline = (Get-Date).AddMinutes($TimeoutMinutes)
while ($true) {
    $listed = $false
    try {
        $versions = Get-ListedVersions
        $listed = $versions -contains $Version
        if (-not $listed) { Write-Host "$ExtensionId does not list $Version yet; newest listed: $($versions | Select-Object -First 1)" }
    }
    catch {
        # A failed query is not an answer: retry it until the deadline, as for a version not listed yet.
        Write-Host "Querying the Marketplace for $ExtensionId failed: $($_.Exception.Message)"
    }
    if ($listed -or (Get-Date) -ge $deadline) { break }
    Start-Sleep -Seconds 30
}

if ($listed) { Write-Host "$ExtensionId lists $Version." }
if ($env:GITHUB_OUTPUT) { Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "listed=$($listed.ToString().ToLowerInvariant())" }
$listed.ToString().ToLowerInvariant()

if ($Require -and -not $listed) {
    $message = "$ExtensionId does not list version $Version"
    if ($TimeoutMinutes -gt 0) { $message += " after $TimeoutMinutes minute(s)" }
    if ($env:GITHUB_ACTIONS -eq 'true') { Write-Host "::error::$message." }
    else { Write-Host "$message." }
    exit 1
}
