<#
.SYNOPSIS
    Monitors Active Directory for locked-out user accounts and detects repeated lockouts.

.DESCRIPTION
    This script queries multiple Active Directory domain controllers to identify
    currently locked-out user accounts. It maintains a rolling history of detected
    lockouts and identifies repeat lockout patterns within a configurable time window.

    If a user exceeds the defined lockout threshold, the script sends an email alert
    with a CSV attachment detailing the affected accounts. Alerts are limited to
    once per user per day to prevent notification fatigue.

    The script is designed to run unattended (e.g., via Windows Task Scheduler)
    at regular intervals such as every 30 minutes.

.AUTHOR
    Sean Bonta

.COMPANY
   

.CREATED
    2026-04-01

.LASTMODIFIED
    2026-04-01

.VERSION
    1.3.6

.REQUIREMENTS
    - PowerShell 5.1+
    - ActiveDirectory module
    - Network access to all specified domain controllers
    - SMTP relay access for email notifications

.CONFIGURATION
    - Domain controllers are defined in $adServers
    - Lockout detection window controlled by $timeWindowMinutes
    - Repeat threshold controlled by $repeatThreshold
    - State/history stored locally under the 'State' directory
    - Email settings must be configured for your environment

.OUTPUTS
    - CSV files containing current lockout snapshots
    - CSV files maintaining historical lockout state
    - Email notifications with CSV attachment when repeat lockouts are detected

.EXAMPLE
    Run manually:
        .\Check_for_Lockout_Accounts.ps1

    Schedule to run every 30 minutes using Task Scheduler.

.NOTES
    A repeated lockout typically indicates cached credentials, mobile devices,
    stale VPN sessions, scheduled tasks, or services using outdated passwords.
    Investigate repeated offenders promptly to prevent account disruption.
#>

# ================= CONFIGURATION =================

# Domain Controllers to query
$adServers = @(
    
)

# State storage
$stateDir       = "$PSScriptRoot\State"
$historyFile    = Join-Path $stateDir 'LockoutHistory.csv'
$dailyAlertFile = Join-Path $stateDir 'DailyAlertState.csv'

# Detection thresholds
$repeatThreshold   = 2
$timeWindowMinutes = 30

# Email settings
$smtpServer       = ''
$smtpPort         = 25
$mailFrom         = ''
$mailTo           = ''
$mailSubjectPrefix = '[AD ALERT]'

# ================= INITIAL SETUP =================

# Ensure state directory exists
if (-not (Test-Path $stateDir)) {
    New-Item -ItemType Directory -Path $stateDir | Out-Null
}

$now   = Get-Date
$today = $now.Date

# ================= LOAD STATE (FORCE ARRAYS) =================

$history = @()
if (Test-Path $historyFile) {
    $history += Import-Csv $historyFile
}

$dailyAlerts = @()
if (Test-Path $dailyAlertFile) {
    $dailyAlerts += Import-Csv $dailyAlertFile
}

$currentResults = @()

# ================= QUERY LOCKED ACCOUNTS =================

foreach ($server in $adServers) {
    try {
        $lockedAccounts = Search-ADAccount -LockedOut -UsersOnly -Server $server

        foreach ($acct in $lockedAccounts) {
            $user = Get-ADUser -Identity $acct.SamAccountName `
                -Server $server `
                -Properties DisplayName, LockoutTime

            $lockoutTimeLocal = $null
            if ($user.LockoutTime -gt 0) {
                $lockoutTimeLocal =
                    [DateTime]::FromFileTime($user.LockoutTime).ToLocalTime()
            }

            $currentResults += [PSCustomObject]@{
                SamAccountName   = $user.SamAccountName
                DisplayName      = $user.DisplayName
                LockoutTimeLocal = $lockoutTimeLocal
                DomainController = $server
                DetectedAt       = $now
            }
        }
    }
    catch {
        Write-Warning "Failed querying $server : $_"
    }
}

# ================= UPDATE HISTORY =================

$history += $currentResults

$cutoff = $now.AddMinutes(-$timeWindowMinutes)

$history = $history |
    Where-Object {
        [DateTime]$_.DetectedAt -ge $cutoff
    }

$history |
    Export-Csv $historyFile -NoTypeInformation -Force

# ================= DETECT REPEAT LOCKOUTS =================

$repeatLockouts = $history |
    Group-Object SamAccountName |
    Where-Object { $_.Count -ge $repeatThreshold }

# ================= FILTER DAILY ALERTS =================

$usersToAlert = foreach ($entry in $repeatLockouts) {
    if (-not ($dailyAlerts | Where-Object {
        $_.SamAccountName -eq $entry.Name -and
        [DateTime]$_.LastAlertDate -eq $today
    })) {
        $entry
    }
}

# ================= EXPORT CURRENT SNAPSHOT =================

$timestamp = $now.ToString('yyyyMMdd-HHmmss')
$currentCsv = Join-Path $stateDir "${timestamp}_CurrentLockedAccounts.csv"

$currentResults |
    Export-Csv $currentCsv -NoTypeInformation -Force

# ================= SEND EMAIL ALERT =================

if ($currentResults.Count -gt 0 -and $usersToAlert.Count -gt 0) {

    $summary = $usersToAlert |
        ForEach-Object {
            "User: $($_.Name) — Lockouts in last $timeWindowMinutes minutes: $($_.Count)"
        } |
        Out-String

    Send-MailMessage `
        -From $mailFrom `
        -To $mailTo `
        -Subject "$mailSubjectPrefix Repeated Account Lockouts Detected" `
        -Body $summary `
        -Attachments $currentCsv `
        -SmtpServer $smtpServer `
        -Port $smtpPort

    # ================= UPDATE DAILY ALERT STATE =================

    foreach ($entry in $usersToAlert) {
        $dailyAlerts += [PSCustomObject]@{
            SamAccountName = $entry.Name
            LastAlertDate  = $today
        }
    }

    $dailyAlerts |
        Sort-Object SamAccountName, LastAlertDate -Unique |
        Export-Csv $dailyAlertFile -NoTypeInformation -Force
}
