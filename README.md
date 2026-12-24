# AD Lockout Reporting

A PowerShell script that monitors Active Directory domain controllers for
locked-out user accounts, detects **repeat lockouts** within a configurable
time window, and emails a CSV alert when a user crosses the threshold —
capped at one alert per user per day to prevent notification fatigue.

Designed to run unattended via Task Scheduler (e.g., every 30 minutes).

## Why repeat lockouts matter

A repeated lockout is rarely a user mistyping a password. It almost always
means something is **authenticating with stale credentials**: a cached
password on a laptop, a mobile device, a stale VPN session, a scheduled task,
or a Windows service running under an old password. Catching these early
prevents both account disruption and missed signs of credential compromise.

## How it works

1. Queries each configured domain controller with `Search-ADAccount
   -LockedOut` and resolves lockout timestamps into local time.
2. Appends results to a rolling history file, trimmed to the detection
   window (default: last 30 minutes).
3. Groups history by account; any account with ≥ 2 lockouts in the window
   is a "repeat offender."
4. Sends one email per offending account per day, attaching a CSV snapshot
   of all currently locked accounts.
5. Maintains its alert state on disk, so restarting the script doesn't
   re-alert everyone.

## Requirements

- Windows PowerShell 5.1+
- ActiveDirectory module (RSAT)
- Network access to the domain controllers in `$adServers`
- Access to an SMTP relay for alerts

## Setup checklist (before first run)

This repository ships with the connection details **deliberately blanked**.
Fill in the `CONFIGURATION` section at the top of the script:

| Variable             | What to put there                                  |
|----------------------|----------------------------------------------------|
| `$adServers`         | Comma-separated list of domain controllers to query |
| `$smtpServer`        | Your internal SMTP relay address                    |
| `$mailFrom`          | Sender address (e.g., `ADAlerts@yourdomain.com`)    |
| `$mailTo`            | Recipient(s) for the alerts                         |

Tuning knobs:

| Variable             | Default | Purpose                                        |
|----------------------|---------|------------------------------------------------|
| `$repeatThreshold`   | 2       | Lockouts within the window before alerting      |
| `$timeWindowMinutes` | 30      | Rolling look-back window                        |

State is stored under a `State\` folder next to the script — keep it on
persistent local disk, not a redirected share that could vanish.

## Scheduling

```powershell
$action  = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument '-NoProfile -ExecutionPolicy Bypass -File "C:\Scripts\Check_for_Lockout_Accounts.ps1"'
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 30)
Register-ScheduledTask -TaskName 'AD Lockout Monitor' -Action $action -Trigger $trigger
```

Run interval should be ≤ half the detection window, so each lockout gets
seen at least twice inside the window.

## Outputs

| File                                   | Contents                                    |
|----------------------------------------|---------------------------------------------|
| `State\LockoutHistory.csv`             | Rolling lockout history (trimmed to window) |
| `State\DailyAlertState.csv`            | Who was alerted today                       |
| `State\<timestamp>_CurrentLockedAccounts.csv` | Snapshot of currently locked accounts (emailed as attachment) |

## Caveats & notes

- **Per-DC counting:** the same lockout event can surface on multiple domain
  controllers, and each sighting counts toward the repeat threshold. That
  makes the detector sensitive (good), but a threshold of 2 can fire on a
  single lockout seen on two DCs. Raise `$repeatThreshold` if that's too
  noisy for your environment.
- **Alert throttle:** the daily-suppression record is written *after* the
  email sends, so a mid-run crash could cause a duplicate alert — the next
  run will re-send.
- The lockout snapshot CSV is written every run, even when empty, to keep
  a floor-level audit trail. Clean the `State\` folder periodically.
- `Search-ADAccount -LockedOut` reflects the PDC emulator's authoritative
  view eventually replicated; querying multiple DCs is intentional so
  lockouts are caught quickly regardless of which DC handled the bad auth.

## License

MIT — see [LICENSE](LICENSE).
