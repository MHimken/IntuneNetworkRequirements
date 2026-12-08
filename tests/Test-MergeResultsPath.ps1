#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
$root = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "INR-merge-$([guid]::NewGuid())")
$scriptFolder = New-Item -ItemType Directory -Path (Join-Path $root.FullName 'script')
$scriptFile = Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\Get-IntuneNetworkRequirements.ps1') -Destination $scriptFolder.FullName -PassThru
$names = 'ResultList_20261208_131215_First.csv', 'ResultList_20261208_122451_Second.csv'

# The result comparison only needs local files. Keep the startup IP lookup offline.
function Invoke-WebRequest { [pscustomobject]@{ Content = '{}' } }
function Read-Host { param($Prompt) 'Y' }

Push-Location -LiteralPath $root.FullName
try {
    foreach ($useDefault in $true, $false) {
        $options = @{ MergeResults = $true; OutputCSV = $true; NoOutput = $true }
        if ($useDefault) {
            $work = $scriptFolder.FullName
        } else {
            $options.WorkingDirectory = '.\other results'
            $options.MergeCSVs = $names
            $work = Join-Path $root.FullName 'other results'
        }
        $inputs = New-Item -ItemType Directory -Path (Join-Path $work 'TestResults') -Force
        for ($i = 0; $i -lt $names.Count; $i++) {
            'ID,URL,Port,Protocol,HTTPStatusCode', "1,endpoint.example,80,TCP,$(200 + $i)" |
                Set-Content -LiteralPath (Join-Path $inputs.FullName $names[$i])
        }

        & $scriptFile.FullName @options
        $output = @(Get-ChildItem -LiteralPath (Join-Path $work 'MergedResults') -Filter 'MergedResults_*.csv' -File)
        if ($output.Count -ne 1) { throw "Expected one merged CSV under $work." }
        $rows = @(Import-Csv -LiteralPath $output[0].FullName)
        if ($rows.Count -ne 2 -or ($rows.ComputerName -join ',') -ne 'First,Second' -or ($rows.HTTPStatusCode -join ',') -ne '200,201' -or ($rows.ComparisonStatus -ne 'Changed')) {
            throw "Expected both changed endpoint results in $($output[0].Name)."
        }
    }
} finally {
    Pop-Location
    Remove-Item -LiteralPath $root.FullName -Recurse -Force
}
