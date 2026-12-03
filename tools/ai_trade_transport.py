"""Manual-only trade-plan transport. No trade API, seller data or purchase actions.

Trusted local user/files are the approval boundary. Remote plans alone cannot
supply candidates. Only numeric native evidence and item fingerprints return.
"""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import time

from ai_trade_approval import APPROVAL_SECONDS, approve_manual_plan, RECEIPT_FIELDS, _write_once
from ai_trade_evidence import ROW_FIELDS, validate_manual_listing_batch
from ai_trade_intake import MAX_INTAKE_BYTES, manual_intake
from ai_trade_mailbox import (BridgeError, ID, MAX_REQUEST, MAX_REPORT, REPO, api,
                              acquire_mailbox_lock, atomic_write, chaos_units, finite_number, read_local,
                              read_remote, verify_private)
from ai_trade_search import validate_trade_search_plan

METRICS = {"CombinedDPS", "TotalEHP", "Life", "Mana", "LifeReserved",
           "ManaReserved", "LifeUnreserved", "ManaUnreserved"}


def validate_plan(plan, league, level, budget):
    validate_trade_search_plan(plan, league, level, budget)
    # Search filters are not native item-affix evidence. Do not silently ignore.
    if plan["minResistance"]:
        raise BridgeError("Manual transport initially requires empty resistance search filters.")
    return plan


def batch_path(root, plan):
    return root / ("manual-" + plan["id"] + ".json")


def load_batch(root, plan):
    path = batch_path(root, plan)
    if path.is_symlink():
        raise BridgeError("Invalid local manual batch storage.")
    batch = read_local(path, MAX_INTAKE_BYTES)
    if type(batch) is not dict or set(batch) != {"version", "plan", "issuedAt", "expiresAt", "rows"}:
        raise BridgeError("Invalid local manual batch.")
    if type(batch["version"]) is not int or batch["version"] != 1 or batch["plan"] != plan:
        raise BridgeError("Manual batch plan mismatch.")
    issued, expires = batch["issuedAt"], batch["expiresAt"]
    if type(issued) is not int or type(expires) is not int or issued <= 0 or expires != issued + APPROVAL_SECONDS:
        raise BridgeError("Invalid manual batch window.")
    digest = hashlib.sha256(json.dumps(plan, sort_keys=True, separators=(",", ":"),
                                       allow_nan=False).encode("utf-8")).hexdigest()
    expected = {"version": 1, "id": plan["id"], "digest": digest,
                "issuedAt": issued, "expiresAt": expires}
    for suffix in (".approved.json", ".used.json"):
        receipt_path = root / "trade-approvals" / (plan["id"] + suffix)
        if receipt_path.is_symlink():
            raise BridgeError("Invalid local approval storage.")
        receipt = read_local(receipt_path, MAX_REQUEST)
        if (type(receipt) is not dict or set(receipt) != RECEIPT_FIELDS
                or type(receipt["version"]) is not int or receipt != expected):
            raise BridgeError("Manual batch lacks matching consumed approval.")
    rows = batch["rows"]
    if type(rows) is not list or any(type(row) is not dict or not ROW_FIELDS <= set(row) for row in rows):
        raise BridgeError("Invalid manual batch rows.")
    # Historical validation uses the original window, not a fabricated new observation.
    normalized = validate_manual_listing_batch(plan, [{k: row[k] for k in ROW_FIELDS} for row in rows],
                                                issued_at=issued, now=expires-1)
    if normalized != rows:
        raise BridgeError("Manual batch evidence changed.")
    return batch


def collect(root, plan, league, level, budget, current_level, read_rows):
    """Explicit console approval, then one fresh local JSON batch; no network."""
    validate_plan(plan, league, level, budget)
    if read_local(root / "request.json", MAX_REQUEST) != plan:
        raise BridgeError("Local manual plan changed.")
    if os.path.lexists(batch_path(root, plan)) or (root / ("result-" + plan["id"] + ".json")).exists():
        raise BridgeError("Manual request already submitted or completed.")
    receipt = approve_manual_plan(root, plan, league, level, budget, current_level)
    with manual_intake(root, plan, league, level, budget, current_level) as session:
        if (root / ("result-" + plan["id"] + ".json")).exists():
            raise BridgeError("Manual request already completed.")
        rows = session.submit_listings(read_rows())
        batch = {"version": 1, "plan": plan, "issuedAt": receipt["issuedAt"],
                 "expiresAt": receipt["expiresAt"], "rows": rows}
        if (read_local(root / "request.json", MAX_REQUEST) != plan
                or not receipt["issuedAt"] <= int(time.time()) < receipt["expiresAt"]):
            raise BridgeError("Manual plan changed or expired before staging.")
        encoded = json.dumps(batch, sort_keys=True, allow_nan=False).encode("utf-8")
        if len(encoded) > MAX_INTAKE_BYTES:
            raise BridgeError("Manual batch exceeds local transport size.")
        # Write privately first, then atomically publish the completed file.
        # The consumed receipt prevents another writer for this ID.
        path = batch_path(root, plan)
        temporary = path.with_suffix(".staging")
        _write_once(temporary, batch)
        if os.path.lexists(path):
            raise BridgeError("Manual batch already exists.")
        os.replace(temporary, path)
    return len(rows)


def cancel(root, plan, league, level, budget):
    """Explicit local cancellation before a batch is published; no native work."""
    validate_plan(plan, league, level, budget)
    folder = root / "trade-intake"
    folder.mkdir(mode=0o700, exist_ok=True)
    if folder.is_symlink() or (folder / "mailbox.lock").is_symlink():
        raise BridgeError("Invalid local intake storage.")
    with acquire_mailbox_lock(folder):
        if read_local(root / "request.json", MAX_REQUEST) != plan:
            raise BridgeError("Local manual plan changed.")
        path = root / ("result-" + plan["id"] + ".json")
        if os.path.lexists(path) or os.path.lexists(batch_path(root, plan)):
            raise BridgeError("Manual request already submitted or completed.")
        report = {"version": 1, "kind": plan["kind"], "id": plan["id"],
                  "league": plan["league"], "generatedAt": int(time.time()),
                  "status": "error", "reason": "manual intake cancelled"}
        temporary = path.with_suffix(".cancel-staging")
        _write_once(temporary, report)
        os.replace(temporary, path)


def validate_cancelled(report, plan):
    if (type(report) is not dict or set(report) != {"version", "kind", "id", "league",
                                                    "generatedAt", "status", "reason"}
            or type(report["version"]) is not int or report["version"] != 1
            or any(report[k] != plan[k] for k in ("kind", "id", "league"))
            or type(report["generatedAt"]) is not int or not 0 < report["generatedAt"] <= int(time.time())
            or report["status"] != "error" or report["reason"] != "manual intake cancelled"):
        raise BridgeError("Invalid local cancellation result.")
    return report


def _tri(v):
    return type(v) is int and v in (-1, 0, 1)


def _metrics(v):
    return type(v) is dict and set(v) == METRICS and all(finite_number(n) for n in v.values())


def validate_result(report, plan, batch):
    def reject():
        raise BridgeError("Invalid manual trade evaluation result.")
    common = {"version", "kind", "id", "league", "generatedAt", "status"}
    if (type(report) is not dict or type(report.get("version")) is not int or report["version"] != 1
            or any(report.get(k) != plan[k] for k in ("kind", "id", "league"))
            or type(report.get("generatedAt")) is not int or report["generatedAt"] < batch["issuedAt"]):
        reject()
    if report.get("status") == "error":
        if set(report) != common | {"reason"} or report["reason"] != "offline calculation unavailable":
            reject()
        return report
    if report.get("status") != "ok" or set(report) != common | {"evaluation"} or report["generatedAt"] >= batch["expiresAt"]:
        reject()
    e = report["evaluation"]
    if (type(e) is not dict or set(e) != {"reference", "referenceGate", "preservation", "rows", "bestPerformance", "bestValue"}
            or not _metrics(e["reference"]) or not _tri(e["referenceGate"])
            or type(e["preservation"]) is not int or e["preservation"] != 7
            or type(e["rows"]) is not list or len(e["rows"]) != len(batch["rows"])):
        reject()
    ordered = []
    for row, listing in zip(e["rows"], batch["rows"]):
        required = {"id", "available", "gate", "preservation", "cost", "remaining", "rank",
                    "validation", "scenarioEligible", "marketConfirmed", "recommendationEligible"}
        if (type(row) is not dict or not required <= set(row) or row["id"] != listing["id"]
                or type(row["available"]) is not int or row["available"] not in (0, 1)
                or type(row["preservation"]) is not int or row["preservation"] != 7
                or any(type(row[k]) is not int or row[k] != 0 for k in ("marketConfirmed", "recommendationEligible"))
                or not _tri(row["gate"]) or not _tri(row["validation"])
                or row["gate"] != row["validation"] or type(row["rank"]) is not int
                or type(row["scenarioEligible"]) is not int or row["scenarioEligible"] not in (0, 1)
                or chaos_units(row["cost"]) != listing["priceUnits"]
                or chaos_units(row["remaining"]) != plan["maxChaos"] * 1000000 - listing["priceUnits"]):
            reject()
        if row["available"] == 1:
            if (set(row) != required | {"score", "perChaos", "stats", "levelGate", "compatibility", "resources", "coverage"}
                    or not _metrics(row["stats"]) or not finite_number(row["score"]) or not finite_number(row["perChaos"])
                    or any(not _tri(row[k]) for k in ("levelGate", "compatibility", "resources", "coverage"))):
                reject()
            gates = [e["referenceGate"], row["levelGate"], row["compatibility"], row["resources"], row["coverage"]]
            expected_gate = 0 if 0 in gates else 1 if all(v == 1 for v in gates) else -1
            if row["gate"] != expected_gate or not math_close(row["perChaos"], row["score"] / row["cost"]):
                reject()
        elif set(row) != required or row["gate"] != (0 if e["referenceGate"] == 0 else -1):
            reject()
        gain = row.get("score")
        eligible = int(row["gate"] == 1 and gain is not None and gain > 1e-6)
        if row["scenarioEligible"] != eligible:
            reject()
        tier = 5 if eligible else 1 if row["gate"] == 0 else 3 if row["gate"] != 1 else 2
        ordered.append((tier, gain, row["cost"], row["id"], row))
    ordered.append((4, 0, 0, "current", None))
    ordered.sort(key=lambda x: (-x[0], x[1] is None, -(x[1] or 0), x[2], x[3]))
    if any(x[4] is not None and x[4]["rank"] != i for i, x in enumerate(ordered, 1)):
        reject()
    eligible = [x[4] for x in ordered if x[0] == 5]
    best_value = min(eligible, key=lambda x: (-x["perChaos"], -x["score"], x["cost"], x["id"]))["id"] if eligible else "current"
    if e["bestPerformance"] != ordered[0][3] or e["bestValue"] != best_value:
        reject()
    return report


def math_close(a, b):
    return finite_number(a) and finite_number(b) and abs(a-b) <= 1e-6 * max(1, abs(a), abs(b))


def trade_cycle(root, args, branch, plan):
    validate_plan(plan, args.league, args.level, args.max_chaos)
    rid = plan["id"]
    name = "result-" + rid + ".json"
    remote_path = "results/" + name
    if read_remote(remote_path, branch, MAX_REPORT) is not None:
        return "Request " + rid + " already returned."
    if not (root / "auto-analysis.enabled").is_file():
        return "Offline analysis paused. Local opt-in marker is missing."
    request_path = root / "request.json"
    if request_path.exists():
        current = read_local(request_path, MAX_REQUEST)
        cid = current.get("id") if type(current) is dict else None
        if not isinstance(cid, str) or not ID.fullmatch(cid):
            raise BridgeError("Existing local request is invalid; inspect it manually.")
        if cid == rid and current != plan:
            raise BridgeError("Remote request changed without a new ID.")
        if cid != rid and not (root / ("result-" + cid + ".json")).exists():
            return "A different local request is still outstanding; complete it first."
    else:
        current = None
    if current != plan:
        if (root / name).exists() or os.path.lexists(batch_path(root, plan)):
            raise BridgeError("Manual request ID already recorded locally.")
        atomic_write(request_path, plan)
    local_report = root / name
    if local_report.is_symlink():
        raise BridgeError("Invalid manual result storage.")
    if not os.path.lexists(batch_path(root, plan)):
        if not local_report.exists():
            return "Manual trade plan awaiting local approval and evidence."
        report = validate_cancelled(read_local(local_report, MAX_REPORT), plan)
    else:
        batch = load_batch(root, plan)
        if not local_report.exists():
            return "Offline analysis ready. PoB will process it automatically."
        report = validate_result(read_local(local_report, MAX_REPORT), plan, batch)
    if verify_private() != branch:
        raise BridgeError("Mailbox default branch changed.")
    encoded = json.dumps(report, indent=2, allow_nan=False).encode("utf-8")
    if len(encoded) > MAX_REPORT:
        raise BridgeError("Report too large.")
    api("repos/" + REPO + "/contents/" + remote_path, "PUT", {
        "message": "Return offline manual trade evaluation " + rid,
        "content": base64.b64encode(encoded).decode("ascii"), "branch": branch,
    })
    return "Returned result " + rid + " to private GitHub mailbox."


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--league", required=True)
    parser.add_argument("--level", required=True, type=int)
    parser.add_argument("--max-chaos", required=True, type=int)
    parser.add_argument("--cancel", action="store_true", help="Cancel a staged plan before submitting evidence.")
    parser.add_argument("--current-level", type=int,
                        help="Current level shown by PoB; native evaluation rechecks it.")
    args = parser.parse_args()
    try:
        local = os.environ.get("LOCALAPPDATA")
        if not local:
            raise BridgeError("LOCALAPPDATA unavailable.")
        root = Path(local) / "PoBTradeBridge"
        plan = read_local(root / "request.json", MAX_REQUEST)
        if args.cancel:
            cancel(root, plan, args.league, args.level, args.max_chaos)
            print("Local manual plan cancelled; mailbox will return cancellation.")
            return 0
        if args.current_level is None:
            raise BridgeError("Current character level required for manual approval.")
        def read_rows():
            print("Manually observe listings now. Save the bounded JSON array locally.")
            print("No search or purchase is performed by this script.")
            return read_local(Path(input("Listing JSON file path: ").strip().strip('"')), MAX_INTAKE_BYTES)
        count = collect(root, plan, args.league, args.level, args.max_chaos, args.current_level, read_rows)
        print("Staged " + str(count) + " manual observations for native evaluation.")
        return 0
    except (BridgeError, OSError, ValueError, EOFError, KeyboardInterrupt):
        print("Manual intake stopped. Check local scope, consent, evidence and expiry; do not reuse a consumed ID.")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
