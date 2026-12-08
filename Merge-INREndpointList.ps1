#Requires -Version 7.0

<#
.SYNOPSIS
    Builds an offline endpoint list for Intune Network Requirements (INR).
.DESCRIPTION
    Combines the Worldwide MEM endpoint feed and optional custom CSV files. Each output
    row identifies one host, port, protocol, and service ID. The headerless CSV can be
    passed directly to INR's -CustomURLFile parameter. Progress and errors are recorded
    in a CMTrace-compatible log.
.PARAMETER MSJsonPath
    Path to a saved response from the MEM endpoint service. Omit to download the live feed.
.PARAMETER CustomURLFile
    Zero or more additional CSV files. Headerless files use URL,Port,Protocol,ID in that
    order. Headered lists can also use Endpoint as the host column. Lines starting with
    a number sign (#) are comments.
.PARAMETER OutputPath
    Path for the new CSV. Defaults to .\INRMergedList.csv. An existing file is preserved.
.PARAMETER AllowBestEffort
    Includes wildcard entries by choosing a matching hostname from the inputs. If no host
    matches, removes a leading *. and replaces any remaining asterisks with INR. Without
    this switch, wildcard entries are skipped. These candidates are not tested for connectivity.
.PARAMETER LogPath
    Existing directory for the log file. Defaults to the current directory.
.PARAMETER LogFile
    Log filename without a directory. Defaults to Merge-INREndpointList_<timestamp>.log
    using a filesystem-safe ISO 8601 timestamp.
.PARAMETER ToConsole
    Writes log messages to the console instead of the log file.
.OUTPUTS
    System.IO.FileInfo. The new CSV file.
.EXAMPLE
    .\Merge-INREndpointList.ps1 -CustomURLFile .\INRCustomList.csv,.\MCC.csv -AllowBestEffort

    Downloads the MEM feed and merges it with two local lists.
.EXAMPLE
    .\Merge-INREndpointList.ps1 -MSJsonPath .\MEM.json -CustomURLFile .\INRCustomList.csv -OutputPath .\Offline.csv

    Creates an endpoint list from saved inputs without making a network request.
.NOTES
    Version: 0.1
    Author: Martin Himken
    Original script name: Merge-INREndpointList.ps1
    Initial creation date: 2026-12-08
    Last change: 2026-12-08
    Changes: Initial endpoint list merger with offline inputs and CMTrace logging.
#>
[CmdletBinding()]
param(
    [string]$MSJsonPath,
    [string[]]$CustomURLFile,
    [string]$OutputPath = '.\INRMergedList.csv',
    [switch]$AllowBestEffort,
    [string]$LogPath = (Get-Location).Path,
    [string]$LogFile,
    [switch]$ToConsole
)

function Initialize-Script {
    if (-not (Get-Command pwsh -CommandType Application -ErrorAction SilentlyContinue) -or $PSVersionTable.PSVersion.Major -lt 7) {
        throw 'PowerShell 7 is required. Run the script with pwsh.'
    }
    if ($ToConsole) { return }
    if (-not $LogFile) {
        $LogFile = "Merge-INREndpointList_$(Get-Date -Format 'yyyy-MM-ddTHH-mm-ss.fffffff').log"
    }
    if ($LogFile -in '.', '..' -or $LogFile -match '[\\/:]' -or $LogFile.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) {
        throw 'LogFile must be a filename. Specify its directory with LogPath.'
    }
    $directory = Get-Item -LiteralPath $LogPath -ErrorAction Stop
    if ($directory -isnot [IO.DirectoryInfo]) { throw "Expected a log directory: $LogPath" }
    $Script:LogFile = Join-Path $directory.FullName $LogFile
    foreach ($dataPath in @($OutputPath, $MSJsonPath) + $CustomURLFile) {
        if ($dataPath -and $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($dataPath) -eq $Script:LogFile) {
            throw 'The log must have a different path from the endpoint inputs and output.'
        }
    }
}

function Write-Log {
    <#
    .DESCRIPTION
    Uses the INR adaptation of Ryan Ephgrave's CMTrace logging function.
    .LINK
    https://www.ephingadmin.com/powershell-cmtrace-log-function/
    #>
    param(
        [string]$Message,
        [string]$Component = 'Merge-INREndpointList',
        [ValidateSet('1', '2', '3')][int]$Type = 1
    )
    if ($Script:ToConsole) {
        switch ($Type) {
            2 { Write-Host "T:$Type C:$Component M:$Message" -BackgroundColor Yellow -ForegroundColor Black }
            3 { Write-Host "T:$Type C:$Component M:$Message" -BackgroundColor Red -ForegroundColor White }
            default { Write-Host "T:$Type C:$Component M:$Message" }
        }
    } else {
        $time = Get-Date -Format 'HH:mm:ss.ffffff'
        $date = Get-Date -Format 'MM-dd-yyyy'
        $logMessage = "<![LOG[$Message]LOG]!><time=`"$time`" date=`"$date`" component=`"$Component`" context=`"`" type=`"$Type`" thread=`"`" file=`"`">"
        $logMessage | Out-File -LiteralPath $Script:LogFile -Append -Encoding utf8 -ErrorAction Stop
        Write-Verbose $Message
    }
}

function New-EndpointRow {
    param([string]$URL, [int]$Port, [string]$Protocol, [int]$ID)
    if (-not $URL.Trim() -or $Port -lt 1 -or $Port -gt 65535 -or $Protocol.Trim() -notin 'TCP', 'UDP' -or $ID -lt 1) {
        throw "Invalid endpoint in ${source}: URL='$URL', Port='$Port', Protocol='$Protocol', ID='$ID'."
    }
    [PSCustomObject]@{ URL = $URL.Trim(); Port = $Port; Protocol = $Protocol.Trim().ToUpperInvariant(); ID = $ID }
}

function Merge-EndpointList {
    if (Test-Path -LiteralPath $OutputPath) { throw "Output already exists: $OutputPath" }
    if ($MSJsonPath) {
        $source = $MSJsonPath
        Write-Log "Reading the saved MEM endpoint feed from $source."
        $feed = Get-Content -LiteralPath $source -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    } else {
        $source = "https://endpoints.office.com/endpoints/Worldwide?ServiceAreas=MEM&clientrequestid=$([guid]::NewGuid())"
        Write-Log "Downloading the Microsoft MEM endpoint feed."
        $feed = Invoke-RestMethod -Uri $source -TimeoutSec 60 -ErrorAction Stop
    }
    if (-not $feed) { throw "Empty Microsoft endpoint feed: $source" }

    $rows = @(
        foreach ($entry in $feed) {
            if (-not $entry.urls) {
                if ($entry.ips) { continue } # INR tests individual hosts, not IP ranges.
                throw "Expected an endpoint set with urls or ips in $source."
            }
            foreach ($protocol in 'TCP', 'UDP') {
                $ports = $entry."${protocol}Ports"
                if (-not $entry.tcpPorts -and -not $entry.udpPorts -and $protocol -eq 'TCP') { $ports = '443' }
                if (-not $ports) { continue }
                foreach ($part in $ports -split ',') {
                    if ($part.Trim() -notmatch '^(\d{1,5})(?:-(\d{1,5}))?$') { throw "Invalid port '$part' for ID $($entry.id) in $source." }
                    $first = [int]$Matches[1]
                    $last = if ($Matches[2]) { [int]$Matches[2] } else { $first }
                    if ($first -lt 1 -or $last -gt 65535 -or $last -lt $first) { throw "Invalid port range '$part' for ID $($entry.id) in $source." }
                    foreach ($port in $first..$last) {
                        foreach ($url in $entry.urls) { New-EndpointRow $url $port $protocol $entry.id }
                    }
                }
            }
        }
        foreach ($source in $CustomURLFile) {
            Write-Log "Reading $source."
            $lines = @(Get-Content -LiteralPath $source -ErrorAction Stop | Where-Object { $_.Trim() -and -not $_.TrimStart().StartsWith('#') })
            if (-not $lines.Count) { throw "No CSV data in $source." }
            $columns = 'URL', 'Port', 'Protocol', 'ID', 'Extra'
            $firstRow = $lines[0] | ConvertFrom-Csv -Header $columns -ErrorAction Stop
            $custom = if ($firstRow.Port -eq 'Port') { $lines | ConvertFrom-Csv -ErrorAction Stop } else { $lines | ConvertFrom-Csv -Header $columns -ErrorAction Stop }
            if (-not $custom) { throw "No endpoint rows in $source." }
            foreach ($row in $custom) {
                if ($row.Extra) { throw "Expected URL,Port,Protocol,ID in headerless CSV $source." }
                $url = if ($row.URL) { $row.URL } else { $row.Endpoint }
                New-EndpointRow $url $row.Port $row.Protocol $row.ID
            }
        }
    )

    if ($AllowBestEffort) {
        $knownHosts = @($rows | Where-Object { -not $_.URL.Contains('*') } | Select-Object -ExpandProperty URL | Sort-Object -Unique)
    }
    $merged = @(foreach ($row in $rows) {
        if ($row.URL.Contains('*')) {
            if (-not $AllowBestEffort) { continue }
            $match = $knownHosts -like $row.URL | Select-Object -First 1
            if ($match) { $row.URL = $match }
            else { $row.URL = ($row.URL -replace '^\*\.', '').Replace('*', 'INR') }
        }
        $row
    })
    $result = @($merged | Sort-Object URL, Port, Protocol, ID -Unique)
    if (-not $result.Count) { throw 'No eligible endpoints to export. Check the inputs or enable -AllowBestEffort for wildcard entries.' }

    # Skip the header explicitly for compatibility with PowerShell 7.0 and INR's positional CSV importer.
    $result | ConvertTo-Csv | Select-Object -Skip 1 | Out-File -LiteralPath $OutputPath -Encoding utf8 -NoClobber -ErrorAction Stop
    Write-Log "Wrote $($result.Count) endpoints to $OutputPath."
    Get-Item -LiteralPath $OutputPath -ErrorAction Stop
}

Initialize-Script
try {
    Merge-EndpointList
} catch {
    Write-Log -Message $_.Exception.Message -Type 3
    throw
}
