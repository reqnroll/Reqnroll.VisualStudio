<#
.SYNOPSIS
    Tests for MarketplaceOidc.psm1. Run: pwsh -File tools/MarketplaceOidc/MarketplaceOidc.Tests.ps1
    Exits with 1 when a test fails. Uses no test framework.
#>
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'MarketplaceOidc.psm1') -Force

$script:failures = 0

function Test-Case([string] $Name, [scriptblock] $Body) {
    try { & $Body; Write-Host "  ok   $Name" }
    catch { $script:failures++; Write-Host "  FAIL $Name`n       $($_.Exception.Message)" }
}

function Assert-Equal($Expected, $Actual, [string] $What = 'value') {
    if ($Expected -cne $Actual) { throw "Expected $What '$Expected' but was '$Actual'." }
}

function Assert-Throws([scriptblock] $Body, [string] $Fragment, [string[]] $Forbidden = @()) {
    $message = $null
    try { & $Body | Out-Null } catch { $message = $_.Exception.Message }
    if ($null -eq $message) { throw "Expected an error containing '$Fragment'." }
    if (-not $message.Contains($Fragment)) { throw "Expected an error containing '$Fragment' but got '$message'." }
    foreach ($secret in $Forbidden) {
        if ($message.Contains($secret)) { throw "The error message leaks '$secret': $message" }
    }
}

# A Send that answers the two requests in order and records them.
function New-FakeSend([object[]] $Responses, [System.Collections.Generic.List[object]] $Calls) {
    $queue = [System.Collections.Generic.Queue[object]]::new($Responses)
    return {
        param($Method, $Uri, $Headers, $Body)
        $Calls.Add(@{ Method = $Method; Uri = $Uri; Headers = $Headers; Body = $Body })
        $next = $queue.Dequeue()
        if ($next -is [scriptblock]) { & $next } else { $next }
    }.GetNewClosure()
}

function New-HttpFailure([string] $ResponseBody) {
    $exception = [System.Net.Http.HttpRequestException]::new('Response status code does not indicate success: 400 (Bad Request).')
    $record = [System.Management.Automation.ErrorRecord]::new($exception, 'WebCmdletWebResponseException', 'InvalidOperation', $null)
    $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($ResponseBody)
    $record
}

$requestUrl = 'https://pipelines.actions.githubusercontent.com/abc/idtoken?api-version=2.0'

Write-Host 'Get-MarketplaceCredential'

Test-Case 'sends the vsce exchange: audience on the GitHub request, api-version and FederatedToken on the Marketplace one' {
    $calls = [System.Collections.Generic.List[object]]::new()
    $send = New-FakeSend @(@{ value = 'oidc-jwt' }, @{ credential = 'marketplace-cred' }) $calls
    $credential = Get-MarketplaceCredential -PublisherName 'Reqnroll' -RequestUrl $requestUrl -RequestToken 'request-token' -Send $send 6>$null

    Assert-Equal 'marketplace-cred' $credential 'credential'
    Assert-Equal 2 $calls.Count 'request count'
    Assert-Equal 'Get' $calls[0].Method 'first method'
    Assert-Equal "$requestUrl&audience=marketplace.visualstudio.com" $calls[0].Uri 'first uri'
    Assert-Equal 'Bearer request-token' $calls[0].Headers.Authorization 'first authorization'
    Assert-Equal 'Post' $calls[1].Method 'second method'
    Assert-Equal 'https://marketplace.visualstudio.com/_apis/gallery/token?api-version=7.2-preview.1' $calls[1].Uri 'second uri'
    Assert-Equal 'FederatedToken oidc-jwt' $calls[1].Headers.Authorization 'second authorization'
    Assert-Equal '{"publisherName":"Reqnroll"}' $calls[1].Body 'second body'
}

Test-Case 'starts the audience query when the request URL has none' {
    $calls = [System.Collections.Generic.List[object]]::new()
    $send = New-FakeSend @(@{ value = 'jwt' }, @{ credential = 'cred' }) $calls
    Get-MarketplaceCredential -PublisherName 'Reqnroll' -RequestUrl 'https://example.test/idtoken' -RequestToken 't' -Send $send 6>$null | Out-Null
    Assert-Equal 'https://example.test/idtoken?audience=marketplace.visualstudio.com' $calls[0].Uri 'uri'
}

Test-Case 'masks all three secrets before the credential is returned' {
    $calls = [System.Collections.Generic.List[object]]::new()
    $send = New-FakeSend @(@{ value = 'oidc-jwt' }, @{ credential = 'marketplace-cred' }) $calls
    $log = Get-MarketplaceCredential -PublisherName 'Reqnroll' -RequestUrl $requestUrl -RequestToken 'request-token' -Send $send 6>&1 |
        Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { "$_" }
    Assert-Equal '::add-mask::request-token|::add-mask::oidc-jwt|::add-mask::marketplace-cred' ($log -join '|') 'log'
}

Test-Case 'requires the job to have id-token: write' {
    Assert-Throws { Get-MarketplaceCredential -PublisherName 'Reqnroll' -RequestUrl '' -RequestToken '' } 'id-token: write'
}

Test-Case 'reports the Marketplace message when the exchange is refused, without a token' {
    $calls = [System.Collections.Generic.List[object]]::new()
    $send = New-FakeSend @(@{ value = 'oidc-jwt' }, { throw (New-HttpFailure '{"message":"No policy matches this workflow."}') }) $calls
    Assert-Throws {
        Get-MarketplaceCredential -PublisherName 'Reqnroll' -RequestUrl $requestUrl -RequestToken 'request-token' -Send $send 6>$null
    } "exchange for publisher 'Reqnroll' failed: No policy matches this workflow." -Forbidden 'oidc-jwt', 'request-token'
}

Test-Case 'reports the userMessage of a refusal that has no message' {
    $calls = [System.Collections.Generic.List[object]]::new()
    $send = New-FakeSend @(@{ value = 'oidc-jwt' }, { throw (New-HttpFailure '{"userMessage":"The token could not be exchanged for the specified publisher."}') }) $calls
    Assert-Throws {
        Get-MarketplaceCredential -PublisherName 'Reqnroll' -RequestUrl $requestUrl -RequestToken 'request-token' -Send $send 6>$null
    } 'failed: The token could not be exchanged for the specified publisher.'
}

Test-Case 'reports a failed GitHub token request' {
    $calls = [System.Collections.Generic.List[object]]::new()
    $send = New-FakeSend @({ throw (New-HttpFailure 'Forbidden') }) $calls
    Assert-Throws {
        Get-MarketplaceCredential -PublisherName 'Reqnroll' -RequestUrl $requestUrl -RequestToken 'request-token' -Send $send 6>$null
    } 'OIDC token request failed: Forbidden' -Forbidden 'request-token'
}

Test-Case 'rejects a response without a token or credential' {
    $calls = [System.Collections.Generic.List[object]]::new()
    Assert-Throws {
        $send = New-FakeSend @(@{ value = '' }) $calls
        Get-MarketplaceCredential -PublisherName 'Reqnroll' -RequestUrl $requestUrl -RequestToken 't' -Send $send 6>$null
    } 'without a token'
    Assert-Throws {
        $send = New-FakeSend @(@{ value = 'jwt' }, @{ other = 1 }) $calls
        Get-MarketplaceCredential -PublisherName 'Reqnroll' -RequestUrl $requestUrl -RequestToken 't' -Send $send 6>$null
    } 'without a credential'
}

if ($script:failures -gt 0) { Write-Host "$($script:failures) test(s) failed."; exit 1 }
Write-Host 'All tests passed.'
