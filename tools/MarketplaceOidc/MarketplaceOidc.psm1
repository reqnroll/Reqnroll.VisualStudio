<#
.SYNOPSIS
    Trusted publishing for the Visual Studio Marketplace from GitHub Actions: exchanges the job's OIDC token for a
    short-lived Marketplace credential.

.DESCRIPTION
    VsixPublisher.exe -oidc does this exchange itself, but its request carries no api-version, which the Marketplace
    rejects (VsixPub0047, https://github.com/microsoft/vsmarketplace/issues/2310). The request below is the one
    `vsce publish --oidc` sends (@vscode/vsce src/oidc.ts); the credential it returns is passed to VsixPublisher.exe
    as -personalAccessToken. Nothing is stored: the credential lives for the job and is masked in its log.

    Once a VsixPublisher.exe that publishes with -oidc is available, ci.yml's publish job can go back to it and this
    module can be deleted.
#>
Set-StrictMode -Version Latest

$script:Audience = 'marketplace.visualstudio.com'
$script:ExchangeApiVersion = '7.2-preview.1'

# The request the module sends, as Invoke-RestMethod does. The tests pass their own in its place.
function Send-MarketplaceOidcRequest {
    param([string] $Method, [string] $Uri, [hashtable] $Headers, [string] $Body)
    $arguments = @{ Method = $Method; Uri = $Uri; Headers = $Headers; ErrorAction = 'Stop' }
    if ($Body) { $arguments.Body = $Body; $arguments.ContentType = 'application/json' }
    Invoke-RestMethod @arguments
}

# The Marketplace's own explanation of a failed request (its JSON `message`), or the exception's, never a token.
function Get-RequestFailureDetail([System.Management.Automation.ErrorRecord] $ErrorRecord) {
    $body = $ErrorRecord.ErrorDetails.Message
    if ($body) {
        try {
            $parsed = $body | ConvertFrom-Json -ErrorAction Stop
            foreach ($name in 'message', 'userMessage') {
                $text = Get-ResponseField $parsed $name
                if ($text) { return [string] $text }
            }
        }
        catch { }
        return $body.Trim()
    }
    return $ErrorRecord.Exception.Message
}

# A response field, or $null when the response lacks it (strict mode throws on a plain property access).
function Get-ResponseField($Response, [string] $Name) {
    if ($null -eq $Response) { return $null }
    if ($Response -is [System.Collections.IDictionary]) { return $Response[$Name] }
    $property = $Response.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}

function Get-MarketplaceCredential {
    <#
    .SYNOPSIS
        Returns a Marketplace credential for publishing as PublisherName, obtained with the GitHub Actions OIDC token.
    .DESCRIPTION
        Needs `permissions: id-token: write` on the job and a trusted publishing policy on the publisher that names
        the repository, workflow and environment. Both the OIDC token and the credential are masked in the job log
        before anything else is written. Throws, without any token in the message, when a request fails.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $PublisherName,
        [string] $MarketplaceUrl = 'https://marketplace.visualstudio.com',
        [string] $RequestUrl = $env:ACTIONS_ID_TOKEN_REQUEST_URL,
        [string] $RequestToken = $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN,
        [scriptblock] $Send = ${function:Send-MarketplaceOidcRequest}
    )

    if (-not $RequestUrl -or -not $RequestToken) {
        throw 'GitHub Actions did not provide an OIDC token request URL and token. Add `permissions: id-token: write` to the job.'
    }
    # The request token authorizes only this job's OIDC requests, but it is no business of the log.
    Write-Host "::add-mask::$RequestToken"

    $separator = if ($RequestUrl.Contains('?')) { '&' } else { '?' }
    try {
        $oidc = & $Send -Method Get -Uri "$RequestUrl${separator}audience=$script:Audience" -Headers @{
            Accept        = 'application/json'
            Authorization = "Bearer $RequestToken"
        }
    }
    catch {
        throw "GitHub Actions OIDC token request failed: $(Get-RequestFailureDetail $_)"
    }
    $oidcToken = Get-ResponseField $oidc 'value'
    if (-not $oidcToken) {
        throw 'GitHub Actions OIDC token request returned a response without a token.'
    }
    Write-Host "::add-mask::$oidcToken"

    $exchangeUri = "$($MarketplaceUrl.TrimEnd('/'))/_apis/gallery/token?api-version=$script:ExchangeApiVersion"
    try {
        $exchange = & $Send -Method Post -Uri $exchangeUri -Headers @{
            Accept        = 'application/json'
            Authorization = "FederatedToken $oidcToken"
            'User-Agent'  = 'Reqnroll.VisualStudio-release'
        } -Body (@{ publisherName = $PublisherName } | ConvertTo-Json -Compress)
    }
    catch {
        throw "Marketplace OIDC token exchange for publisher '$PublisherName' failed: $(Get-RequestFailureDetail $_)"
    }
    $credential = Get-ResponseField $exchange 'credential'
    if (-not $credential) {
        throw 'Marketplace OIDC token exchange returned a response without a credential.'
    }
    Write-Host "::add-mask::$credential"
    return [string] $credential
}

Export-ModuleMember -Function Get-MarketplaceCredential
