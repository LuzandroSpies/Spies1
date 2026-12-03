# Farm Feed Checks: website

**Live:** https://farm-feed-checks.vercel.app (Vercel project `farm-feed-checks` on the personal account). The installer download redirects to the zip in this branch on GitHub, so keep this branch (or update the redirect in `vercel.json`).

A private website that shows the result of every farm's feed check.

* **Farm PCs** have the Farm Feed Check installed. It checks the farm's Box folders every hour,
  following the IDEAL FEEDING flowcharts, and sends the result here.
* **You** open the website on any phone or computer. Every farm is shown as **FAIL**, **OFFLINE**
  (no check for 3 hours), **WARN** or **OK**. Problem farms come first, with the fix from the
  flowchart for each problem.

## How it's built

| Part | Where |
|---|---|
| Dashboard page | `index.html` |
| Farm PCs send results to | `POST /api/report` (header `x-farm-key`) |
| Dashboard reads | `GET /api/farms` (dashboard password) |
| Installer download | `/FarmFeedCheck-Setup.zip` (built from `farm-feed-checks/agent`) |
| Storage | Private Vercel Blob store (latest result per farm, plus one per day) |

## Settings (Vercel environment variables)

| Name | What |
|---|---|
| `DASHBOARD_PASSWORD` | Password to open the dashboard |
| `FARM_KEY` | Key the farm PCs use to send results. You type it into the installer. |
| `BLOB_READ_WRITE_TOKEN` | Added automatically when the Blob store is connected to the project |
| `STALE_HOURS` | Optional, default 3: hours without a check before a farm shows as OFFLINE |

## Build the installer zip

After the site has its address, build the installer so it already knows the website:

```
python farm-feed-checks/agent/build_installer.py --url https://YOUR-SITE.vercel.app --out farm-feed-dashboard/FarmFeedCheck-Setup.zip
```

## Run locally

```
cd farm-feed-dashboard
FARM_KEY=test DASHBOARD_PASSWORD=test node dev-server.mjs   # http://localhost:3000
npm test
```
