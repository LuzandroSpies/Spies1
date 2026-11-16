# Farm feed checks

Automates the daily "did the feed export properly, and is the feed OK?" check for farms on
**DelPro** and **Afimilk**.

## How it works

```
 OFFICE PC                         BOX                          FARM PC (via TeamViewer)
 ─────────                         ───                          ────────────────────────
 Run-DailySummary.bat  ◄─ reads ─  Farm A\feed file            Box Drive syncs Farm A\ here
   checks every farm's              Farm A\_FarmCheck\  ─sync─►  Run-FarmCheck.bat
   feed file through Box            Farm A\_FarmCheck\reports ◄─ writes today's result
   + collects each farm's           Farm B\...
     PC result
   → summary.html / email
```

* **On the farm PC** (`Run-FarmCheck.bat`): the check sits in the farm's own Box folder, so Box
  syncs it to their PC. **Nothing is installed.** During the TeamViewer session you double-click it,
  or let it run by itself every morning (see *Run it automatically*). It checks:
  * today's feed file **arrived** on time, isn't empty, and isn't an exact copy of yesterday's
  * **feed values**: no blanks, text or negative numbers, and nothing outside the min/max you set
  * **changes vs yesterday**: cows whose amount jumped more than X%, total feed changed more
    than Y%, and cows added or gone
  * **DelPro / AfiFarm picked the file up**: the file left the import folder, or the import log
    says it succeeded
  * the **farm software is running**, and its **database service** (SQL Server) is running
  * optional **database queries**, e.g. "the last feed import date in the DelPro database is today"
  * **disk space**

  The result shows on screen in green, yellow or red, and is saved to `_FarmCheck\reports\`, which Box
  syncs back to the office.
* **In the office** (`Run-DailySummary.bat`): it checks every farm's feed file directly in Box
  (no TeamViewer needed for that part) and collects the farm-PC results. It flags any farm whose
  PC check hasn't run yet, then opens one summary page, with problem farms at the top. It can also
  email the summary.

Result colors: **OK** = fine · **WARN** = have a look · **FAIL** = something is wrong ·
**SKIP** = not set up / nothing to check.

## Setup (once)

### 1. Office PC
1. Copy this whole `farm-feed-checks` folder to the office PC, e.g. `C:\FarmFeedChecks`.
   Don't put it inside a farm's Box folder.
2. Copy `office-config.example.json` to `office-config.json` and fill in:
   * `boxRoot`: the Box Drive folder that holds one folder per farm, e.g.
     `"%USERPROFILE%\\Box\\Farm Feed"` (in JSON, every `\` is written `\\`)
   * `farms`: one line per farm, with its folder name and system (`DelPro` or `Afimilk`)
3. Right-click `Install-FarmTools.ps1` and choose **Run with PowerShell**. It creates `_FarmCheck\` in
   every farm folder with the scripts and a starter `farm-config.json`. Run it again any time
   the scripts are updated. It never overwrites a farm's settings.

### 2. Each farm: fill in `<farm folder>\_FarmCheck\farm-config.json`
Open it in Notepad. The defaults follow the **IDEAL FEEDING flowcharts** (DelPro and Afimilk) and
work as they are. Every day they check the farm's Box folder (from the office too, no TeamViewer):

| Folder | Must hold | If not (the fix shown in the report) |
|---|---|---|
| `BCSProcess` | 1 `COWS BCS` file with today's date | DelPro: Annexure D1 (unless the farm has a BCS camera: delete that rule). Afimilk: Annexure A1 |
| `Input` | `BCS`, `IDEAL WEIGHT`, `IMPORT`, `INVOER A..G` with today's date, and as many `MENU` as `INVOER` files | DelPro: Annexure D1. Afimilk: Annexure A1. Afimilk also warns when a Menu was changed after the Invoere: run the server again |
| `Output` | nothing (files younger than 60 min are allowed) | Run the FinFarm server |
| `Process` | nothing (files younger than 60 min are allowed) | DelPro: rename `IMPORT1`, `IMPORT2`... to `IMPORT` one at a time, or check the ISO Processor import path. Afimilk: Annexure C1 / C2 |
| `Reports` | (Afimilk only) must exist | |

Before `fileMustArriveBy` (default 06:00), yesterday's dates are not flagged yet. On the farm PC it
also checks that Box Drive is running and, for Afimilk, that Windows' date format is
day/month/year (Annexure D3). The import reports inside DelPro (ISO Error Monitoring) and
AfiControl (Data import) still have to be looked at on screen, as the flowcharts describe.

The settings below are for the optional feed-value check (`"checkFeedFile": true`), which reads
one plain CSV/text feed file and checks its numbers. It is off in the templates because the
Invoer files' format differs per farm. Fill in what you know:

| Setting | What to put |
|---|---|
| `filePattern` | Name of the feed file, e.g. `"*.csv"` or `"Feed_*.txt"` |
| `fileMustArriveBy` | Time the file must be in Box, e.g. `"06:00"` |
| `importFolder` | Where the farm software picks the file up. `"."` = the farm's Box folder (the usual case). It can also be a full path on the farm PC, e.g. `"C:\\DelPro\\Import"` |
| `file.keyColumn` | The cow / group ID column, e.g. `"Cow"` |
| `file.requiredColumns` | Columns that must be in the file |
| `file.numericColumns` | The feed columns and their allowed range, e.g. `{ "FeedKg": { "min": 0, "max": 30 } }`. Leave as `null` to auto-check all number columns (blanks and negatives only) |
| `file.maxChangePercent` | Flag a cow whose amount changed more than this % since the last file (default 30) |
| `file.maxTotalChangePercent` | Flag the total changing more than this % (default 15) |
| `file.delimiter` / `hasHeader` / `skipLines` | Only if the file isn't a normal CSV with a header row |
| `importConfirmation` | How to tell the farm software took the file in (see below) |
| `requiredPrograms` | Farm-software program names that must be running |
| `requiredServices` | Windows services that must be running (e.g. its SQL Server) |
| `databaseChecks` | Optional queries (see below) |

**Finding program and service names (on the farm PC, through TeamViewer):**
* Program: Task Manager → **Details** tab → the name of the DelPro / AfiFarm program, e.g.
  `"Something.exe"`.
* Service: press Win+R → `services.msc` → double-click the SQL Server entry → copy the
  **Service name** (e.g. `MSSQL$SQLEXPRESS`). In JSON, write it as `"MSSQL$SQLEXPRESS"`.

**`importConfirmation` (did DelPro / AfiFarm take the file in?):**
* `"type": "fileMoved"`: the software moves or deletes the file after importing it. Set
  `processedFolder` if it moves it somewhere (e.g. `"C:\\DelPro\\Import\\Done"`). Any file still
  sitting in the import folder after `pickupWithinMinutes` counts as **not imported**.
* `"type": "logFile"`: the software writes an import log. Set `logFile` (wildcards OK, e.g.
  `"C:\\ProgramData\\...\\Import*.log"`), plus `successPattern` / `errorPattern` (the words to look for).
* `"type": "none"`: skip this check.

**`databaseChecks` (optional):** DelPro and AfiFarm keep their data in a SQL Server database on
the farm PC. If you know the table that holds the feed or import data (ask DeLaval / Afimilk support,
or look with SQL Server Management Studio), add a read-only query. For example, "the latest
import date must be today":
```json
"databaseChecks": [
  { "name": "Last feed import",
    "connectionString": "Server=.\\SQLEXPRESS;Database=DATABASE_NAME;Integrated Security=True;Connect Timeout=10",
    "query": "SELECT MAX(SomeDateColumn) FROM SomeTable",
    "expect": "dateIsToday" }
]
```
`expect` can be `notEmpty`, `dateIsToday`, `dateWithinHours` (add `"hours": 24`) or `range`
(add `"min"` / `"max"`). Only single `SELECT` queries are allowed, so the tool can never change
the farm's data.

## Daily routine

1. **Office:** double-click `Run-DailySummary.bat`. The summary opens in the browser.
2. For each farm the summary flags (**FAIL**, **WARN**, or "PC check not run"): connect with
   TeamViewer, open the farm's Box folder → `_FarmCheck` → double-click **`Run-FarmCheck.bat`**.
   You'll see the results right there, and they're saved for the office.
3. Run `Run-DailySummary.bat` again to see everything in one place.

## Run it automatically

* **Office**, every morning at 07:30: right-click `Install-DailySchedule.ps1` → Run with
  PowerShell, or run:
  `powershell -ExecutionPolicy Bypass -File Install-DailySchedule.ps1 -Role Office -Time 07:30`
* **Farm PC** (only if the farmer is OK with it): through TeamViewer, open the farm's `_FarmCheck`
  folder, right-click `Install-DailySchedule.ps1` → Run with PowerShell (default is the farm role at
  07:00, or run it with `-Role Farm -Time 06:30`). After that, the farm check runs by itself every
  morning and you only need TeamViewer when something is red. Remove it with `-Remove`.
  No admin rights are needed. It runs while the farmer's Windows user is logged in.

## Email the summary (optional)

In `office-config.json`, set `email.enabled` to `true` and fill in the server, from and to. Run
`Save-EmailCredential.ps1` once to save the login (for Gmail or Microsoft 365 use an *app password*).
It is stored encrypted, and only that Windows user on that PC can read it. `"send": "problems"` sends
an email only when something isn't OK.

## Troubleshooting

* **"CANNOT START: Config file ... is not valid JSON"**: a missing comma or quote, or a single `\`
  in a path. Paste the file into https://jsonlint.com to find the line.
* **Window flashes and closes**: run the `.bat` from a Command Prompt to see the message.
* **"running scripts is disabled"**: always start through the `.bat` files. They bypass
  that setting for this script only.
* **Nothing to compare with**: day-to-day comparisons start after the first run, because each
  run keeps a copy of the file in `_FarmCheck\history\` (30 days).

## Tests

```
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
```
These also run on Windows (PowerShell 5.1 and 7) in GitHub Actions on every push
(`.github/workflows/farm-feed-checks.yml`).
