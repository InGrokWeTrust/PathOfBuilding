"""Local request helper for the experimental PoB AI Trader bridge (Windows).
No network requests, GitHub credentials, or Path of Exile credentials are used.
"""
import argparse
import json
import os
import pathlib
import uuid

SLOTS = ("Weapon 2", "Ring 1", "Ring 2", "Amulet", "Belt", "Gloves", "Body Armour")

def bounded_int(low, high):
    def parse(value):
        number = int(value)
        if not low <= number <= high:
            raise argparse.ArgumentTypeError(f"must be between {low} and {high}")
        return number
    return parse

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    request = sub.add_parser("request")
    request.add_argument("--slot", choices=SLOTS, required=True)
    request.add_argument("--league", required=True)
    request.add_argument("--chaos", type=bounded_int(1, 10000), required=True)
    request.add_argument("--level", type=bounded_int(1, 100), required=True)
    for element in ("fire", "cold", "lightning", "chaos"):
        request.add_argument("--min-" + element, type=bounded_int(0, 200), default=0)
    sub.add_parser("latest")
    args = parser.parse_args()
    local = os.environ.get("LOCALAPPDATA")
    if not local:
        parser.error("LOCALAPPDATA is unavailable; use Windows")
    root = pathlib.Path(local) / "PoBTradeBridge"
    root.mkdir(parents=True, exist_ok=True)
    if args.action == "latest":
        results = sorted(root.glob("result-*.json"), key=lambda p: p.stat().st_mtime, reverse=True)
        if not results:
            parser.error("No completed requests yet")
        print(results[0])
        print(results[0].read_text(encoding="utf-8"))
        return
    job = {
        "version": 1,
        "id": uuid.uuid4().hex,
        "slot": args.slot,
        "league": args.league,
        "maxChaos": args.chaos,
        "maxLevel": args.level,
        "minResistance": {
            element: getattr(args, "min_" + element)
            for element in ("fire", "cold", "lightning", "chaos")
        },
    }
    target = root / "request.json"
    temporary = root / ("request-" + job["id"] + ".tmp")
    temporary.write_text(json.dumps(job, indent=2), encoding="utf-8")
    os.replace(temporary, target)
    print("Request:", target)
    print("Expected result:", root / ("result-" + job["id"] + ".json"))
    print("In the authenticated PoB Trader, press AI Search (local) once.")

if __name__ == "__main__":
    main()
