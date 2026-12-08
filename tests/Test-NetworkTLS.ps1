#Requires -Version 7.0
$ErrorActionPreference = 'Stop'

$path = Join-Path $PSScriptRoot '..\Get-IntuneNetworkRequirements.ps1'
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
if ($errors) { throw ($errors -join "`n") }
$probe = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Test-Network' }, $false)
. ([scriptblock]::Create($probe.Extent.Text))

function Write-Log { param($Message, $Component, $Type) }
function Get-ProxyRoutes {
    param($TargetUri)
    [pscustomobject]@{ ConnectionMethod = 'Direct'; ProxyAddress = ''; ProxyBypassed = $false }
    [pscustomobject]@{ ConnectionMethod = 'WinHTTP'; ProxyAddress = 'http://proxy.example:80'; ProxyBypassed = $false }
}
function Test-DNS { param($DNSTarget) $true }
function Test-TCPPort { param($TCPTarget, $TCPPort) $true }
function Test-HTTP { param($HTTPURL, $HTTPPort, $Route) [pscustomobject]@{ StatusCode = 404; Error = $null } }
function Test-SSL {
    param($SSLTarget, $SSLPort, $ProxyAddress)
    if ($SSLPort -eq 80) { throw "Attempted TLS on port 80 (proxy: '$ProxyAddress')." }
    [pscustomobject]@{ SSLTest = $false; AuthException = 'HandshakeFailure' }
}

$script:FinalResultList = [System.Collections.ArrayList]::new()
foreach ($port in 443, 80) {
    Test-Network ([pscustomobject]@{ url = 'target.example'; port = $port; protocol = 'TCP' })
    $rows = @($script:FinalResultList | Where-Object port -eq $port)
    if ($rows.Count -ne 2) { throw "Expected direct and proxy results for port $port." }
    foreach ($row in $rows) {
        if (-not $row.DNSResult -or -not $row.TCPResult -or $row.HTTPStatusCode -ne 404) { throw "Lost connectivity results for port $port." }
        if ($port -eq 80) {
            foreach ($field in 'SSLTest', 'SSLProtocol', 'Issuer', 'AuthException', 'KnownCRL', 'SSLInterception') {
                if (-not [string]::IsNullOrEmpty($row.$field)) { throw "HTTP should leave $field blank." }
            }
        } elseif ($row.SSLTest -ne $false -or $row.AuthException -ne 'HandshakeFailure') {
            throw 'Expected the HTTPS handshake failure to be reported.'
        }
    }
}
