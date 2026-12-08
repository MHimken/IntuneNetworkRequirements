#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
$merge = Join-Path $PSScriptRoot '..\Merge-INREndpointList.ps1'
$dir = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))
Push-Location -LiteralPath $dir.FullName
try {
    @'
[
  {"id":69,"urls":["fixed.example","*.events.example","api*.unknown.example"],"tcpPorts":"80,443","udpPorts":"500-501"},
  {"id":84,"ips":["192.0.2.0/24"],"tcpPorts":"443"}
]
'@ | Set-Content .\MEM.json
    @'
# No header
"FIXED.example", 443, TCP, 69
"a.events.example", 443, TCP, 9983
'@ | Set-Content .\A.csv
    @'
Endpoint,Port,Protocol,SourceIdentifier,ID
"fixed.example",443,TCP,Diagnostics,9983
"*.fallback.example",80,TCP,CRL,9993
'@ | Set-Content .\B.csv
    $params = @{ MSJsonPath = '.\MEM.json'; CustomURLFile = '.\A.csv', '.\B.csv' }
    $plain = & $merge @params
    $defaultLog = @(Get-ChildItem -File -Filter 'Merge-INREndpointList_*.log')
    if ($plain -isnot [IO.FileInfo] -or $defaultLog.Count -ne 1 -or -not (Select-String -LiteralPath $defaultLog[0].FullName -Pattern 'Wrote 6 endpoints.*type="1"' -Quiet)) {
        throw 'Expected a CSV file object and a separate CMTrace completion record.'
    }
    $best = & $merge @params -OutputPath .\Best.csv -AllowBestEffort -ToConsole 6>$null
    $header = 'URL', 'Port', 'Protocol', 'ID'
    $expected = @(
        'fixed.example,80,TCP,69', 'fixed.example,443,TCP,69', 'fixed.example,500,UDP,69', 'fixed.example,501,UDP,69'
        'a.events.example,443,TCP,9983', 'fixed.example,443,TCP,9983'
    )
    foreach ($file in $plain, $best) {
        if ($file.FullName -eq $best.FullName) {
            $expected += foreach ($name in 'a.events.example', 'apiINR.unknown.example') {
                "$name,80,TCP,69", "$name,443,TCP,69", "$name,500,UDP,69", "$name,501,UDP,69"
            }
            $expected += 'fallback.example,80,TCP,9993'
        }
        $actual = Import-Csv -LiteralPath $file.FullName -Header $header | ForEach-Object { $_.URL, $_.Port, $_.Protocol, $_.ID -join ',' }
        if (Compare-Object $expected $actual) { throw "Unexpected endpoint tuples in $($file.Name)." }
    }

    $badInput = '.\Bad.csv'
    'broken.example,abc,TCP,69' | Set-Content $badInput
    $failure = try { & $merge -MSJsonPath .\MEM.json -CustomURLFile $badInput -OutputPath .\Invalid.csv -LogFile 'errors.log'; $null } catch { $_ }
    if (-not $failure -or (Test-Path .\Invalid.csv)) { throw 'Malformed input must not produce a partial export.' }
    if (-not (Select-String -LiteralPath .\errors.log -Pattern 'type="3"' -Quiet)) { throw 'Expected a CMTrace error record in the named log.' }

    '[{"id":84,"ips":["192.0.2.0/24"],"tcpPorts":"443"}]' | Set-Content .\MEM.json
    $failure = try { & $merge -MSJsonPath .\MEM.json -AllowBestEffort -OutputPath .\Invalid.csv -LogFile 'errors.log'; $null } catch { $_ }
    if ($failure.Exception.Message -notlike 'No eligible endpoints*' -or (Test-Path .\Invalid.csv)) { throw 'An IP-only feed must report that there are no eligible hosts.' }
} finally {
    Pop-Location
    foreach ($log in Get-ChildItem -LiteralPath $dir.FullName -File -Filter 'Merge-INREndpointList_*.log') { Remove-Item -LiteralPath $log.FullName }
    foreach ($name in 'MEM.json', 'A.csv', 'B.csv', 'INRMergedList.csv', 'Best.csv', 'Bad.csv', 'Invalid.csv', 'errors.log') {
        $file = Join-Path $dir.FullName $name
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
    }
    $dir.Delete()
}
