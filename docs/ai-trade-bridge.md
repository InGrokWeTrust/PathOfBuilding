# Experimental AI Trader bridge — phase 1

This branch adds an opt-in local request runner to PoB's existing Trader. It uses PoB's own weighted search generator, authenticated trade requests and item calculation engine. It does not add an OAuth client, proxy, external trade endpoints or purchases.

**Not yet tested in the live Windows runtime.** Do not replace your normal installed PoB; keep it as a fallback. Do not copy your Settings.xml or tokens to GitHub. Authentication in a development checkout may be separate from your normal installation.

## Windows test

1. Install Git if needed. Use a new directory:
   ```powershell
   git clone --single-branch --branch feature/ai-trade-bridge https://github.com/InGrokWeTrust/PathOfBuilding.git PathOfBuilding-AI
   cd PathOfBuilding-AI
   ```
2. Launch `runtime\Path{space}of{space}Building.exe` from the checkout, as described in CONTRIBUTING.md. Import a copy of your build, select Sunder, and open Items > Trade for these items. Authorise PoB through its normal official website flow if required. Select PC and your actual league; set trade type and Fetch Pages (2 initially).
3. In PowerShell in the checkout, using the latest verified build's requirements as an example:
   ```powershell
   python tools/ai_trade_bridge.py request --slot "Weapon 2" --league Covens --chaos 10 --level 75 --min-lightning 45 --min-cold 2 --min-fire 12
   ```
   These are example filters from an older build; use the actual current level and resistance needs. The resistance floors refer to the new item's total resistance, not the character's total.
4. Click **AI Search (local)** once in Trader. Keep PoB open and do not edit the build or configuration until completion. Do not run other searches concurrently. Normal PoB rate limiting applies.
5. A file named `result-<id>.json` should be written in `%LOCALAPPDATA%\PoBTradeBridge`. Use `python tools/ai_trade_bridge.py latest` to inspect the newest completed report. Upload the JSON to the build conversation if you choose.

## Output

The result includes the search URL (if returned by PoB), candidate raw item text, quoted chaos price, calculated baseline and candidate statistics and weighted score. It excludes seller names, whispers, credentials, account identifiers, and raw trade responses. Score uses the native weighted ratio with DPS 1, EHP 1, life 0.5; it is not a percent gain. Compare actual elemental caps and attributes separately. Results are ranked by score, with cheaper items first on ties. The search URL is for the whole query, not a guaranteed individual item URL.

The bridge searches equipped non-unique items only in supported slots. This deliberately protects the core Juggernaut uniques. It performs one native weighted search per click, not the iterative weight-adjusted search, and therefore may miss some candidates. No quality normalization is applied to candidates. The required level and budget are search filters; verify socket links, colours, actual equip requirements and final prices before buying. The current bridge does not enforce three linked sockets or all attribute caps. Result timestamps reflect report creation, not listing freshness.

## What is not implemented

- Automatic GitHub request delivery and return of results to ChatGPT.
- Unattended headless live trade.
- Direct purchase or equipment replacement.
- Private transport authentication and integration tests.

Use a dedicated private exchange repository or another authorized private transport for later phases; never commit private reports, builds, tokens, or Settings.xml to this public fork. This branch is isolated from dev. No automatic network or repository publishing is performed by the added code.

## Smoke test checklist

- Invalid request and wrong league rejected without a search.
- Request for Crown of Eyes slot rejected without a search.
- One valid shield request returns either an explicit error report or matching chaos listings within the budget.
- Compare one candidate's stats against PoB's regular Trader under the same build configuration.
- Duplicate completed request rejected; no items purchased or equipped.
- Check no private data or tokens are present in the report.

## Phase 2 — private GitHub mailbox (experimental)

The helper `tools/ai_trade_mailbox.py` stages one request from a dedicated
**private** GitHub repository and returns its completed JSON report to that same repository.
It does not execute trade searches. It checks the repository visibility before each
exchange, validates request IDs, league, slots, level and locally approved budget,
and refuses to replace an outstanding local request.

1. Create `InGrokWeTrust/pob-trade-exchange` as a **private** repository, initialized
   with a README. Grant the existing ChatGPT GitHub connection access to this new
   repository only as needed. Do not put exchange data in the public source fork.
2. Install GitHub CLI locally if missing: `winget install --id GitHub.cli -e`.
   In a new terminal, use `gh auth login --hostname github.com --web` and complete
   the official sign-in flow. Never send tokens to ChatGPT or commit them to GitHub.
   A dedicated, appropriately scoped local credential is preferable where available.
3. Pull the updated source branch. From the existing checkout run:
   ```powershell
   git pull --ff-only
   python tools/ai_trade_mailbox.py --league Covens --level 75 --max-chaos 3 --watch
   ```
   Change the league, level and local maximum budget to match your current build.
4. The assistant writes a validated version-1 request to the private repository's
   default branch as `request.json`. Every new request must have a unique ID.
   Only one request may be outstanding. Do not change a request until its
   corresponding result has been returned.
5. When the helper stages it, review the request and click **AI Search (local)**
   in the authenticated Trader. The mailbox checks for the matching completed report
   every 30 seconds and uploads it as `results/result-<id>.json` to the private repository.
   ChatGPT can fetch that file through its GitHub connection, if granted access.
   No purchase or equip operation occurs. Stop the helper with Ctrl+C.

Example request schema (fictional ID; do not reuse):
```json
{
  "version": 1,
  "id": "example-shield-001",
  "slot": "Weapon 2",
  "league": "Covens",
  "maxChaos": 3,
  "maxLevel": 75,
  "minResistance": {"lightning": 45, "fire": 12, "cold": 2}
}
```

This phase is not yet tested end to end. It uses no new GGG endpoints and does
not expose PoE authentication. The private repository retains uploaded reports
in Git history; do not change its visibility. The helper stops on errors and
does not retry trade calls. GGG's published developer docs do not establish that
third-party forks or unattended trade automation are approved under PoB's OAuth
registration. Confirm permission before expanding that functionality. This
mailbox automates transport only; it intentionally preserves manual user
initiation of the existing PoB trade search.
