#Requires -Version 7.0
$ErrorActionPreference = 'Stop'

# Load just the lookup; running the full script would start network tests.
$path = Join-Path $PSScriptRoot '..\Get-IntuneNetworkRequirements.ps1'
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
if ($errors) { throw ($errors -join "`n") }
$lookup = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-URLsFromID' }, $false)
. ([scriptblock]::Create($lookup.Extent.Text))

$script:ManualURLs = @'
id,url,port,protocol
9983,diagnostics.example,443,TCP
9987,ncsi.example,80,TCP
'@ | ConvertFrom-Csv
$script:M365ServiceURLs = @()
$script:URLsToVerify = [System.Collections.ArrayList]::new()

foreach ($ids in @((69, 9983), (9983, 69))) {
    if (-not (Get-URLsFromID -IDs $ids) -or $script:URLsToVerify.Count -ne 1 -or $script:URLsToVerify[0].url -ne 'diagnostics.example') {
        throw "Expected the custom Diagnostics endpoint for IDs $ids"
    }
}

$script:M365ServiceURLs = @'
id,url,port,protocol
165,time.example,123,UDP
9987,ncsi.example,80,TCP
9987,another-ncsi.example,443,TCP
'@ | ConvertFrom-Csv
if (-not (Get-URLsFromID -IDs 165, 9987 -FilterPort 123) -or ($script:URLsToVerify.url -join ',') -ne 'ncsi.example,another-ncsi.example') {
    throw 'Expected both NCSI endpoints, without the excluded port or the cross-source duplicate'
}

if ((Get-URLsFromID -IDs 165, 69 -FilterPort 123) -or $script:URLsToVerify.Count -ne 0) {
    throw 'Expected false and no leftover endpoints when no requested ID has an eligible row'
}
