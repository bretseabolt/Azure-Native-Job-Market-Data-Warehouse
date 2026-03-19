<#
.SYNOPSIS
    Triggers an Azure Data Factory pipeline run and monitors its status until completion.

.DESCRIPTION
    Demonstrates PowerShell automation for Azure Data Factory:
    - Triggering pipeline runs via Az.DataFactory
    - Polling-based status monitoring
    - Detailed run statistics retrieval
    - Email notification on failure (optional)

.PARAMETER ResourceGroupName
    Azure resource group containing the Data Factory.

.PARAMETER DataFactoryName
    Name of the Azure Data Factory instance.

.PARAMETER PipelineName
    Pipeline to trigger. Default: PL_IngestJobData.

.PARAMETER PollIntervalSeconds
    Seconds between status checks. Default: 30.

.PARAMETER TimeoutMinutes
    Maximum wait time before timeout. Default: 120.

.PARAMETER NotifyEmail
    Email address for failure notifications. Optional.

.EXAMPLE
    .\Start-ADFPipeline.ps1 -ResourceGroupName "rg-jobmarket" -DataFactoryName "adf-jobmarket-dev"

.NOTES
    Author:  Bret Seabolt
    Created: 2026-03-18
    Requires: Az.DataFactory module, Az.Accounts (authenticated session)
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ResourceGroupName,

    [Parameter(Mandatory)]
    [string]$DataFactoryName,

    [string]$PipelineName = "PL_IngestJobData",
    [int]$PollIntervalSeconds = 30,
    [int]$TimeoutMinutes = 120,
    [string]$NotifyEmail = "",
    [string]$LogPath = (Join-Path $PSScriptRoot "..\..\logs\adf-pipeline.log")
)

# ──────────────────────────────────────────────
#  Logging
# ──────────────────────────────────────────────

$LogDir = Split-Path $LogPath -Parent
if (-not (Test-Path $LogDir)) { New-Item -Path $LogDir -ItemType Directory -Force | Out-Null }

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $entry = "[$timestamp] [$Level] $Message"
    Write-Host $entry
    Add-Content -Path $LogPath -Value $entry
}

# ──────────────────────────────────────────────
#  Prerequisites
# ──────────────────────────────────────────────

Write-Log "=== ADF Pipeline Trigger Started ==="
Write-Log "Factory: $DataFactoryName | Pipeline: $PipelineName"

if (-not (Get-Module -ListAvailable -Name Az.DataFactory)) {
    Write-Log "Az.DataFactory module not found. Installing..." -Level "WARN"
    Install-Module -Name Az.DataFactory -Force -AllowClobber -Scope CurrentUser
}
Import-Module Az.DataFactory -ErrorAction Stop

# Verify Azure connection
try {
    $context = Get-AzContext
    if (-not $context) {
        Write-Log "Not logged in to Azure. Run Connect-AzAccount first." -Level "ERROR"
        exit 1
    }
    Write-Log "Azure context: $($context.Account.Id) | Subscription: $($context.Subscription.Name)"
}
catch {
    Write-Log "Azure context error: $($_.Exception.Message)" -Level "ERROR"
    exit 1
}

# ──────────────────────────────────────────────
#  Trigger Pipeline Run
# ──────────────────────────────────────────────

try {
    Write-Log "Triggering pipeline: $PipelineName..."

    $runResponse = Invoke-AzDataFactoryV2Pipeline `
        -ResourceGroupName $ResourceGroupName `
        -DataFactoryName $DataFactoryName `
        -PipelineName $PipelineName

    $runId = $runResponse
    Write-Log "Pipeline triggered. Run ID: $runId"
}
catch {
    Write-Log "Failed to trigger pipeline: $($_.Exception.Message)" -Level "ERROR"
    exit 1
}

# ──────────────────────────────────────────────
#  Monitor Pipeline Run
# ──────────────────────────────────────────────

$startTime = Get-Date
$timeoutTime = $startTime.AddMinutes($TimeoutMinutes)
$finalStatus = "Unknown"

Write-Log "Monitoring run (poll: ${PollIntervalSeconds}s, timeout: ${TimeoutMinutes}m)..."

while ((Get-Date) -lt $timeoutTime) {
    try {
        $run = Get-AzDataFactoryV2PipelineRun `
            -ResourceGroupName $ResourceGroupName `
            -DataFactoryName $DataFactoryName `
            -PipelineRunId $runId

        $status = $run.Status
        $elapsed = ((Get-Date) - $startTime).ToString("mm\:ss")
        Write-Log "  Status: $status | Elapsed: $elapsed"

        if ($status -in @("Succeeded", "Failed", "Cancelled")) {
            $finalStatus = $status
            break
        }
    }
    catch {
        Write-Log "Status check error: $($_.Exception.Message)" -Level "WARN"
    }

    Start-Sleep -Seconds $PollIntervalSeconds
}

if ($finalStatus -eq "Unknown") {
    Write-Log "Pipeline run TIMED OUT after $TimeoutMinutes minutes." -Level "ERROR"
    $finalStatus = "TimedOut"
}

# ──────────────────────────────────────────────
#  Retrieve Activity Run Details
# ──────────────────────────────────────────────

try {
    Write-Log "Retrieving activity details..."

    $filterParams = @{
        ResourceGroupName = $ResourceGroupName
        DataFactoryName   = $DataFactoryName
        PipelineRunId     = $runId
        RunStartedAfter   = $startTime.AddHours(-1)
        RunStartedBefore  = (Get-Date).AddHours(1)
    }

    $activities = Get-AzDataFactoryV2ActivityRun @filterParams

    Write-Log ""
    Write-Log "  Activity Results:"
    Write-Log "  ─────────────────────────────────────"

    foreach ($activity in $activities) {
        $duration = if ($activity.DurationInMs) {
            [Math]::Round($activity.DurationInMs / 1000, 1)
        } else { "N/A" }

        $logMsg = '  {0}: {1} ({2}s)' -f $activity.ActivityName, $activity.Status, $duration
        Write-Log $logMsg

        # For copy activities, show row counts
        if ($activity.Output -and $activity.Output.rowsCopied) {
            Write-Log "    Rows copied: $($activity.Output.rowsCopied)"
            Write-Log "    Data read:   $($activity.Output.dataRead) bytes"
            Write-Log "    Data written: $($activity.Output.dataWritten) bytes"
        }
    }
}
catch {
    Write-Log "Could not retrieve activity details: $($_.Exception.Message)" -Level "WARN"
}

# ──────────────────────────────────────────────
#  Failure Notification
# ──────────────────────────────────────────────

if ($finalStatus -notin @("Succeeded") -and $NotifyEmail) {
    try {
        Write-Log ('Sending failure notification to ' + $NotifyEmail + '...')

        $subject = 'ADF Pipeline FAILED: {0} ({1})' -f $PipelineName, $DataFactoryName
        $body = @"
Pipeline: $PipelineName
Factory:  $DataFactoryName
Run ID:   $runId
Status:   $finalStatus
Time:     $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")

Check Azure portal for details:
https://adf.azure.com/monitoring/pipelineruns/$runId
"@

        # Using Send-MailMessage (or replace with Logic App / SendGrid webhook)
        $mailParams = @{
            To          = $NotifyEmail
            From        = 'adf-alerts@jobmarket-dw.com'
            Subject     = $subject
            Body        = $body
            SmtpServer  = 'smtp.office365.com'
            Port        = 587
            UseSsl      = $true
            ErrorAction = 'Stop'
        }
        Send-MailMessage @mailParams

        Write-Log 'Notification sent.'
    }
    catch {
        Write-Log "Notification failed: $($_.Exception.Message)" -Level "WARN"
    }
}

# ──────────────────────────────────────────────
#  Summary
# ──────────────────────────────────────────────

$totalElapsed = ((Get-Date) - $startTime).ToString("hh\:mm\:ss")

Write-Log ""
Write-Log "═══════════════════════════════════════"
Write-Log "  Pipeline:  $PipelineName"
Write-Log "  Status:    $finalStatus"
Write-Log "  Run ID:    $runId"
Write-Log "  Duration:  $totalElapsed"
Write-Log "═══════════════════════════════════════"
Write-Log "=== ADF Pipeline Trigger Finished ==="

# Exit with appropriate code
if ($finalStatus -eq 'Succeeded') { exit 0 } else { exit 1 }
