"""Private GitHub mailbox for PoB AI Trader, using the local GitHub CLI login.

Only transfers JSON requests/results. Never invokes trade, launches the game,
reads game files, or transfers PoB authentication credentials.
"""
import argparse
import base64
import json
import math
import os
from pathlib import Path
import re
import subprocess
import time

from ai_resource_summary import summarize

REPO = "InGrokWeTrust/pob-trade-exchange"
SLOTS = {"Weapon 2", "Ring 1", "Ring 2", "Amulet", "Belt", "Gloves", "Body Armour"}
COMBINATION_SLOTS = SLOTS | {"Weapon 1", "Helmet", "Boots"}
ELEMENTS = {"fire", "cold", "lightning", "chaos"}
ID = re.compile(r"[A-Za-z0-9_-]{1,64}")
MAX_REQUEST = 16384
MAX_REPORT = 1024 * 1024

class BridgeError(Exception):
    pass

def api(path, method="GET", payload=None, missing_ok=False):
    args = ["gh", "api", "--hostname", "github.com", "--method", method, path]
    data = None
    if payload is not None:
        args += ["--input", "-"]
        data = json.dumps(payload)
    try:
        proc = subprocess.run(args, input=data, capture_output=True,
                              text=True, encoding="utf-8", timeout=60,
                              creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)
    except FileNotFoundError:
        raise BridgeError("Install GitHub CLI (gh) and authenticate locally.") from None
    except subprocess.TimeoutExpired:
        raise BridgeError("GitHub request timed out.") from None
    if proc.returncode:
        if missing_ok and "HTTP 404" in proc.stderr:
            return None
        raise BridgeError("GitHub request failed; check local gh login and repository access.")
    try:
        return json.loads(proc.stdout)
    except ValueError:
        raise BridgeError("Unexpected GitHub response.") from None

def verify_private():
    meta = api("repos/" + REPO)
    if not isinstance(meta, dict) or meta.get("private") is not True or meta.get("visibility") != "private":
        raise BridgeError("Refusing to exchange data: repository is not private.")
    if str(meta.get("full_name", "")).lower() != REPO.lower():
        raise BridgeError("Unexpected repository identity.")
    if meta.get("archived") or meta.get("disabled"):
        raise BridgeError("Exchange repository is not writable.")
    return meta["default_branch"]

def read_remote(path, branch, limit):
    entry = api("repos/" + REPO + "/contents/" + path + "?ref=" + branch, missing_ok=True)
    if entry is None:
        return None
    if not isinstance(entry, dict) or entry.get("type") != "file" or entry.get("encoding") != "base64":
        raise BridgeError("Unexpected remote file format.")
    if not isinstance(entry.get("size"), int) or entry["size"] > limit:
        raise BridgeError("Remote file too large.")
    try:
        data = base64.b64decode(entry["content"].replace("\n", ""), validate=True)
        if len(data) > limit:
            raise ValueError("too large")
        return json.loads(data)
    except (ValueError, KeyError, TypeError):
        raise BridgeError("Invalid remote JSON.") from None

def finite_number(value):
    return type(value) in (int, float) and -1e308 <= value <= 1e308 and math.isfinite(value)


# Same bounded integer accounting as Modules.AIBudget. Never round a price.
CHAOS_SCALE = 1_000_000


def chaos_units(value):
    if not finite_number(value) or not 0 <= value <= 10000:
        raise BridgeError("Invalid chaos amount.")
    units = math.floor(value * CHAOS_SCALE + 0.5)
    if units / CHAOS_SCALE != value:
        raise BridgeError("Chaos amount exceeds supported six-decimal precision.")
    return units


def currency_account(max_chaos, items):
    if type(max_chaos) is not int or not 1 <= max_chaos <= 10000:
        raise BridgeError("Invalid chaos limit.")
    if not isinstance(items, list) or not 1 <= len(items) <= 3:
        raise BridgeError("Invalid currency item count.")
    total = 0
    for item in items:
        if not isinstance(item, dict):
            raise BridgeError("Invalid currency item.")
        units = chaos_units(item.get("amount"))
        if "equipped" in item:
            if item["equipped"] is not True or units != 0:
                raise BridgeError("Equipped references must be free.")
        elif units == 0:
            raise BridgeError("Replacement price must be positive.")
        total += units
    remaining = max_chaos * CHAOS_SCALE - total
    return total, remaining


def validate_combination_request(job, league, budget):
    if set(job) != {"version", "kind", "id", "league", "maxChaos", "combinations"}:
        raise BridgeError("Invalid combination request fields.")
    if type(job["version"]) is not int or job["version"] != 1 or job["league"] != league:
        raise BridgeError("Invalid combination version or league.")
    if not isinstance(job["id"], str) or not ID.fullmatch(job["id"]):
        raise BridgeError("Invalid combination request ID.")
    if type(job["maxChaos"]) is not int or not 1 <= job["maxChaos"] <= min(budget, 10000):
        raise BridgeError("Combination budget exceeds local approval.")
    rows = job["combinations"]
    if not isinstance(rows, list) or not 1 <= len(rows) <= 8:
        raise BridgeError("Expected one to eight combinations.")
    seen = set()
    for row in rows:
        if not isinstance(row, dict) or set(row) != {"id", "items"}:
            raise BridgeError("Invalid combination fields.")
        key = row["id"]
        if not isinstance(key, str) or not ID.fullmatch(key) or key in seen:
            raise BridgeError("Invalid or duplicate combination ID.")
        seen.add(key)
        items = row["items"]
        if not isinstance(items, list) or not 2 <= len(items) <= 3:
            raise BridgeError("Expected two or three distinct slots.")
        slots = set()
        for item in items:
            if not isinstance(item, dict) or set(item) not in (
                {"slot", "amount", "equipped"}, {"slot", "amount", "itemText"}
            ):
                raise BridgeError("Invalid combination item fields.")
            slot, amount = item["slot"], item["amount"]
            if not isinstance(slot, str) or slot not in COMBINATION_SLOTS or slot in slots:
                raise BridgeError("Invalid or duplicate combination slot.")
            slots.add(slot)
            if not finite_number(amount) or not 0 <= amount <= job["maxChaos"]:
                raise BridgeError("Invalid combination item price.")
            if "equipped" in item:
                if item["equipped"] is not True or amount != 0:
                    raise BridgeError("Equipped references must be free.")
            else:
                raw = item["itemText"]
                try:
                    valid_raw = isinstance(raw, str) and 1 <= len(raw.encode("utf-8")) <= 4096 and "\x00" not in raw
                except UnicodeError:
                    valid_raw = False
                if not valid_raw:
                    raise BridgeError("Invalid combination item text.")
                if amount <= 0:
                    raise BridgeError("Replacement price must be positive.")
        _, remaining = currency_account(job["maxChaos"], items)
        if remaining < 0:
            raise BridgeError("Combination exceeds budget.")
    # Local pretty-printing and ASCII escaping can expand the remote payload.
    if len(json.dumps(job, indent=2, allow_nan=False).encode("utf-8")) > MAX_REQUEST:
        raise BridgeError("Staged combination request exceeds local size limit.")
    return job


def validate_passive_request(job, league):
    if not isinstance(job, dict) or set(job) != {"version", "kind", "id", "league", "expectedLevel", "expectedPointsUsed",
                    "confirmedFree", "refundBudget", "candidates"}:
        raise BridgeError("Invalid passive request fields.")
    if type(job["version"]) is not int or job["version"] != 1 or job["kind"] != "passive" or job["league"] != league:
        raise BridgeError("Invalid passive version or league.")
    if not isinstance(job["id"], str) or not ID.fullmatch(job["id"]):
        raise BridgeError("Invalid passive request ID.")
    for key, lo, hi in (("expectedLevel", 1, 100), ("expectedPointsUsed", 0, 300),
                        ("confirmedFree", 0, 6), ("refundBudget", 0, 6)):
        if type(job[key]) is not int or not lo <= job[key] <= hi:
            raise BridgeError("Invalid passive point or level allowance.")
    rows = job["candidates"]
    if not isinstance(rows, list) or not 1 <= len(rows) <= 4:
        raise BridgeError("Expected one to four passive candidates.")
    seen = {"reference"}
    for row in rows:
        if not isinstance(row, dict) or set(row) != {"id", "add", "remove"}:
            raise BridgeError("Invalid passive candidate fields.")
        key = row["id"]
        if not isinstance(key, str) or not ID.fullmatch(key) or key in seen:
            raise BridgeError("Invalid or duplicate passive candidate ID.")
        seen.add(key)
        if not isinstance(row["add"], list) or not isinstance(row["remove"], list):
            raise BridgeError("Invalid passive node arrays.")
        nodes = row["add"] + row["remove"]
        if not 1 <= len(nodes) <= 6 or any(type(n) is not int or not 1 <= n <= 2147483647 for n in nodes):
            raise BridgeError("Invalid passive node IDs or count.")
        if len(set(nodes)) != len(nodes):
            raise BridgeError("Duplicate passive node.")
    if len(json.dumps(job, indent=2, allow_nan=False).encode("utf-8")) > MAX_REQUEST:
        raise BridgeError("Staged passive request exceeds local size limit.")
    return job


GEM_ID = re.compile(r"Metadata/Items/Gems/[A-Za-z0-9_]+")


def validate_gem_request(job, league):
    def integer(v, low, high):
        return type(v) is int and low <= v <= high

    def identifier(v):
        return isinstance(v, str) and ID.fullmatch(v) is not None

    def gem_id(v):
        return isinstance(v, str) and len(v) <= 160 and GEM_ID.fullmatch(v) is not None

    if not isinstance(job, dict) or set(job) != {
        "version", "kind", "id", "league", "expectedLevel", "candidates"
    }:
        raise BridgeError("Invalid gem request fields.")
    if (type(job["version"]) is not int or job["version"] != 1 or job["kind"] != "gem"
            or not isinstance(job["league"], str) or not 1 <= len(job["league"].encode("utf-8")) <= 100
            or job["league"] != league or not identifier(job["id"]) or not integer(job["expectedLevel"], 1, 100)):
        raise BridgeError("Invalid gem request identity or level.")
    rows = job["candidates"]
    if not isinstance(rows, list) or not 1 <= len(rows) <= 4:
        raise BridgeError("Expected one to four gem candidates.")
    seen = {"reference"}
    for row in rows:
        if (not isinstance(row, dict) or set(row) != {"id", "groupIndex", "changes"}
                or not identifier(row["id"]) or row["id"] in seen
                or not integer(row["groupIndex"], 1, 100)
                or not isinstance(row["changes"], list) or not 1 <= len(row["changes"]) <= 3):
            raise BridgeError("Invalid gem candidate.")
        seen.add(row["id"])
        targets = set()
        for change in row["changes"]:
            if (not isinstance(change, dict) or set(change) != {
                "gemIndex", "expectedGemId", "expectedLevel", "expectedQuality", "gemId", "level", "quality"
            } or not integer(change["gemIndex"], 1, 100) or change["gemIndex"] in targets
                    or not gem_id(change["expectedGemId"]) or not gem_id(change["gemId"])
                    or not integer(change["expectedLevel"], 1, 100) or not integer(change["expectedQuality"], 0, 100)
                    or not integer(change["level"], 1, 41) or not integer(change["quality"], 0, 23)):
                raise BridgeError("Invalid gem change.")
            targets.add(change["gemIndex"])
            if (change["expectedGemId"], change["expectedLevel"], change["expectedQuality"]) == (
                    change["gemId"], change["level"], change["quality"]):
                raise BridgeError("Gem request contains a no-op.")
    if len(json.dumps(job, indent=2, allow_nan=False).encode("utf-8")) > MAX_REQUEST:
        raise BridgeError("Staged gem request exceeds local size limit.")
    return job


def validate_reservation_request(job, league):
    def integer(v, lo, hi):
        return type(v) is int and lo <= v <= hi

    def identifier(v):
        return isinstance(v, str) and ID.fullmatch(v) is not None

    def gem_id(v):
        return isinstance(v, str) and len(v) <= 160 and GEM_ID.fullmatch(v) is not None

    if (not isinstance(job, dict) or set(job) != {"version", "kind", "id", "league", "expectedLevel", "candidates"}
            or type(job["version"]) is not int or job["version"] != 1 or job["kind"] != "reservation"
            or not identifier(job["id"]) or not isinstance(job["league"], str)
            or not 1 <= len(job["league"].encode("utf-8")) <= 100 or job["league"] != league
            or not integer(job["expectedLevel"], 1, 100)):
        raise BridgeError("Invalid reservation request.")
    rows = job["candidates"]
    if not isinstance(rows, list) or not 1 <= len(rows) <= 4:
        raise BridgeError("Invalid reservation candidate count.")
    seen = {"reference"}
    for row in rows:
        if (not isinstance(row, dict) or set(row) not in ({"id", "changes"}, {"id", "changes", "efficiency"})
                or not identifier(row["id"]) or row["id"] in seen or not isinstance(row["changes"], list)
                or not (0 if "efficiency" in row else 1) <= len(row["changes"]) <= 4):
            raise BridgeError("Invalid reservation candidate.")
        seen.add(row["id"])
        if "efficiency" in row:
            e = row["efficiency"]
            if (not isinstance(e, dict) or set(e) != {"scope", "delta"}
                    or e["scope"] not in ("All", "Life", "Mana") or not integer(e["delta"], -50, 100)
                    or e["delta"] == 0):
                raise BridgeError("Invalid reservation efficiency.")
        targets = set()
        for c in row["changes"]:
            if (not isinstance(c, dict) or set(c) != {"groupIndex", "gemIndex", "expectedGemId", "expectedLevel",
                    "expectedQuality", "gemId", "level", "quality"}
                    or not integer(c["groupIndex"], 1, 100) or not integer(c["gemIndex"], 1, 100)
                    or not gem_id(c["expectedGemId"]) or not gem_id(c["gemId"])
                    or not integer(c["expectedLevel"], 1, 100) or not integer(c["expectedQuality"], 0, 100)
                    or not integer(c["level"], 1, 41) or not integer(c["quality"], 0, 23)):
                raise BridgeError("Invalid reservation change.")
            target = (c["groupIndex"], c["gemIndex"])
            if target in targets or (c["expectedGemId"], c["expectedLevel"], c["expectedQuality"]) == (
                    c["gemId"], c["level"], c["quality"]):
                raise BridgeError("Duplicate or no-op reservation change.")
            targets.add(target)
    if len(json.dumps(job, indent=2, allow_nan=False).encode("utf-8")) > MAX_REQUEST:
        raise BridgeError("Reservation request exceeds size limit.")
    return job


def validate_budget_request(job, league, budget):
    if (not isinstance(job, dict) or set(job) != {"version", "kind", "id", "league",
            "expectedLevel", "maxChaos", "offers"} or type(job["version"]) is not int
            or job["version"] != 1 or job["kind"] != "budget" or job["league"] != league
            or not isinstance(job["id"], str) or not ID.fullmatch(job["id"])
            or type(job["expectedLevel"]) is not int or not 1 <= job["expectedLevel"] <= 100
            or type(job["maxChaos"]) is not int or not 1 <= job["maxChaos"] <= min(budget, 10000)):
        raise BridgeError("Invalid budget request or local approval.")
    offers = job["offers"]
    if not isinstance(offers, list) or not 1 <= len(offers) <= 3:
        raise BridgeError("Invalid budget offer count.")
    seen = {"current"}
    for offer in offers:
        if not isinstance(offer, dict):
            raise BridgeError("Invalid budget offer.")
        currency = offer.get("currency")
        fields = {"id", "slot", "currency", "itemText"}
        if currency == "chaos":
            fields.add("amount")
        elif currency != "unknown":
            raise BridgeError("Unsupported budget currency.")
        if (set(offer) != fields or not isinstance(offer["id"], str)
                or not ID.fullmatch(offer["id"]) or offer["id"] in seen
                or not isinstance(offer["slot"], str) or offer["slot"] not in COMBINATION_SLOTS):
            raise BridgeError("Invalid budget offer identity or slot.")
        seen.add(offer["id"])
        raw = offer["itemText"]
        try:
            valid_raw = isinstance(raw, str) and 1 <= len(raw.encode("utf-8")) <= 4096 and "\x00" not in raw
        except UnicodeError:
            valid_raw = False
        if not valid_raw or (currency == "chaos" and chaos_units(offer["amount"]) <= 0):
            raise BridgeError("Invalid budget item text or price.")
    if len(json.dumps(job, indent=2, allow_nan=False).encode("utf-8")) > MAX_REQUEST:
        raise BridgeError("Budget request exceeds local size limit.")
    return job


# Reconstruct the bounded plan independently of Lua. Excluded offers do not
# enter subset enumeration, and every subset is accounted in integer units.
def budget_expected(job):
    offers, plans, excluded = [], {}, {}
    cap = job["maxChaos"] * CHAOS_SCALE
    for offer in job["offers"]:
        key = offer["id"]
        if offer["currency"] == "unknown":
            excluded[key] = ("unknown_price", None)
        elif chaos_units(offer["amount"]) > cap:
            excluded[key] = ("over_budget", offer["amount"])
        else:
            offers.append(offer)
    offers.sort(key=lambda v: v["id"])
    for mask in range(1, 2 ** len(offers)):
        items = [v for i, v in enumerate(offers) if mask & (1 << i)]
        ids = tuple(v["id"] for v in items)
        key = "+".join(ids)
        units = sum(chaos_units(v["amount"]) for v in items)
        if len({v["slot"] for v in items}) != len(items):
            excluded[key] = ("slot_conflict", None)
        elif units > cap:
            excluded[key] = ("over_budget", units / CHAOS_SCALE)
        else:
            plans[key] = (ids, units)
    return plans, excluded


BUDGET_HARD = ("AttributeRequirementsMet", "ElementalResistanceCapsMet", "MainSkillManaAffordable",
               "AISocketRequirementsMet", "AICombinationMainSkillMet", "AIBudgetItemsMet", "AIBudgetSkillsMet")
BUDGET_STATS = set(BUDGET_HARD) | {
    "CombinedDPS", "TotalEHP", "Life", "Mana", "LifeUnreserved", "ManaUnreserved",
    "AIGemResourceStatus", "AIBudgetPreservationMet", "AIBudgetAffordable", "AIBudgetReferenceMet",
    "AIBudgetScoreKnown", "AIBudgetWeightedGain", "AIBudgetValidationStatus",
    "AIBudgetCompatibilityMet", "AIBudgetResourceMet", "AIGemResourceActivationMet",
    "AIGemResourceReservationMet", "AIGemResourceLifeBurstMargin", "AIResourceManaComplete",
    "AIResourceLifeComplete", "AIResourceSkillCount", "AIResourceCalculatedCount",
    "AIManaFullPoolBurstMargin", "AIManaAllRatesCombatMargin", "AIRecoveryLifeAllRatesCombatMargin",
}


def budget_evidence(values):
    return 0 if 0 in values else 1 if all(v == 1 for v in values) else -1


def budget_close(a, b):
    return finite_number(a) and finite_number(b) and math.isclose(a, b, rel_tol=1e-9, abs_tol=1e-8)


def validate_budget_report(report, job):
    def require(ok):
        if not ok:
            raise BridgeError("Invalid budget report evidence, identity, accounting or ranking.")
    common = {"version", "kind", "id", "league", "generatedAt", "status"}
    require(isinstance(report, dict) and type(report.get("version")) is int
            and all(report.get(k) == job[k] for k in ("version", "kind", "id", "league"))
            and type(report.get("generatedAt")) is int and report["generatedAt"] > 0)
    if report.get("status") == "error":
        require(set(report) == common | {"reason"} and report["reason"] == "offline calculation unavailable")
        return report
    require(report.get("status") == "ok" and set(report) == common | {
        "baseline", "maxChaos", "best", "allocations", "marginal", "rawFrontier", "validatedFrontier"})
    require(type(report["maxChaos"]) is int and report["maxChaos"] == job["maxChaos"])
    baseline = report["baseline"]
    require(isinstance(baseline, dict) and all(finite_number(v) for v in baseline.values())
            and type(baseline.get("CharacterLevel")) is int and baseline["CharacterLevel"] == job["expectedLevel"]
            and baseline.get("AIBudgetPreservationCategories") == 7 and baseline.get("AIBudgetPreservationMet") == 1
            and baseline.get("AIBudgetReferenceMet") in (-1, 0, 1))
    reference = baseline["AIBudgetReferenceMet"]
    plans, excluded = budget_expected(job)
    rows = report["allocations"]
    require(isinstance(rows, list) and len(rows) == 1 + len(plans) + len(excluded))
    seen, ranked, nodes = set(), [], {}
    cap = job["maxChaos"] * CHAOS_SCALE
    basic = {"id", "rank", "classification", "validation", "eligible", "marketConfirmed"}
    for rank, row in enumerate(rows, 1):
        require(isinstance(row, dict) and basic <= set(row)
                and isinstance(row["id"], str) and row["id"] not in seen
                and type(row["rank"]) is int and row["rank"] == rank
                and type(row["marketConfirmed"]) is int and row["marketConfirmed"] == 0
                and type(row["eligible"]) is int and row["eligible"] in (0, 1)
                and type(row["validation"]) is int and row["validation"] in (-1, 0, 1))
        key = row["id"]
        seen.add(key)
        if key == "current":
            require(set(row) == basic | {"cost", "remaining", "gain"}
                    and finite_number(row["gain"]) and row["gain"] == 0
                    and chaos_units(row["cost"]) == 0 and chaos_units(row["remaining"]) == cap
                    and row["validation"] == reference)
            tier, cls, eligible = 4, "retain_current", 0
            nodes[key] = ((), 0, 0, reference == 1)
        elif key in excluded:
            cls, cost = excluded[key]
            require(set(row) == basic | ({"cost"} if cost is not None else set())
                    and (cost is None or finite_number(row["cost"]) and row["cost"] == cost)
                    and row["validation"] == -1)
            tier, eligible = 0, 0
        else:
            require(key in plans)
            ids, units = plans[key]
            require(basic | {"cost", "remaining"} <= set(row)
                    and set(row) <= basic | {"cost", "remaining", "gain", "perChaos", "stats"}
                    and chaos_units(row["cost"]) == units and chaos_units(row["remaining"]) == cap - units)
            stats = row.get("stats", {})
            require(isinstance(stats, dict) and set(stats) <= BUDGET_STATS
                    and all(finite_number(v) for v in stats.values()))
            if "stats" in row:
                flags = set(BUDGET_HARD) | {"AIGemResourceStatus", "AIBudgetPreservationMet",
                    "AIBudgetAffordable", "AIBudgetReferenceMet", "AIBudgetScoreKnown",
                    "AIBudgetValidationStatus", "AIBudgetCompatibilityMet", "AIBudgetResourceMet",
                    "AIGemResourceActivationMet", "AIGemResourceReservationMet",
                    "AIResourceManaComplete", "AIResourceLifeComplete"}
                require(all(type(stats[k]) is int and stats[k] in (-1, 0, 1) for k in flags & set(stats))
                        and ("AIResourceSkillCount" not in stats or type(stats["AIResourceSkillCount"]) is int
                             and 0 <= stats["AIResourceSkillCount"] <= 10000)
                        and ("AIResourceCalculatedCount" not in stats or type(stats["AIResourceCalculatedCount"]) is int
                             and 0 <= stats["AIResourceCalculatedCount"] <= 24)
                        and stats.get("AIBudgetPreservationMet") == 1 and stats.get("AIBudgetAffordable") == 1
                        and stats.get("AIBudgetReferenceMet") == reference
                        and stats.get("AIBudgetScoreKnown") in (0, 1))
            gain = stats.get("AIBudgetWeightedGain") if stats.get("AIBudgetScoreKnown") == 1 else None
            require(("gain" in row) == (gain is not None) and ("perChaos" in row) == (gain is not None))
            if gain is not None:
                require(budget_close(row["gain"], gain) and budget_close(row["perChaos"], gain / row["cost"]))
                weights = {"CombinedDPS": 1, "TotalEHP": 1, "Life": 0.5}
                require(all(baseline.get(k, 0) > 0 and k in stats and stats[k] >= 0 for k in weights))
                expected = (sum(stats[k] / baseline[k] * w for k, w in weights.items()) / 2.5 - 1) * 100
                require(budget_close(gain, expected))
            compat = budget_evidence([stats.get(k) for k in BUDGET_HARD])
            # Independently reconstruct the existing conservative all-skill
            # stress gate; an aggregate flag alone is not sufficient evidence.
            margins = [stats.get(k) for k in ("AIManaFullPoolBurstMargin",
                       "AIManaAllRatesCombatMargin", "AIRecoveryLifeAllRatesCombatMargin")]
            stress = budget_evidence([(-1 if v is None else 0 if v < 0 else 1) for v in margins]
                                     + [1 if stats.get(k) == 1 else -1 for k in
                                        ("AIResourceManaComplete", "AIResourceLifeComplete")])
            life_burst = stats.get("AIGemResourceLifeBurstMargin")
            count = stats.get("AIResourceSkillCount")
            resource = budget_evidence([stats.get("AIGemResourceActivationMet"),
                stats.get("AIGemResourceReservationMet"), stress,
                -1 if life_burst is None else 0 if life_burst <= 0 else 1,
                1 if count is not None and 0 < count <= 24 and count == stats.get("AIResourceCalculatedCount") else -1])
            if "stats" in row:
                require(stats.get("AIGemResourceStatus", -1) == resource)
            validation = budget_evidence([compat, resource, 1 if gain is not None else -1,
                                          stats.get("AIBudgetPreservationMet"), stats.get("AIBudgetAffordable"),
                                          stats.get("AIBudgetReferenceMet")])
            if "stats" in row:
                require(stats.get("AIBudgetCompatibilityMet") == compat and stats.get("AIBudgetResourceMet") == resource
                        and stats.get("AIBudgetValidationStatus") == validation)
            if validation != 0 and reference != 1:
                validation = -1
            require(row["validation"] == validation)
            if validation == 0:
                tier, cls, eligible = 1, "incompatible", 0
            elif validation != 1:
                tier, cls, eligible = 3, "unverified", 0
            elif gain <= 1e-6:
                tier, cls, eligible = 2, "no_improvement", 0
            else:
                tier, cls, eligible = 5, "validated_scenario", 1
            nodes[key] = (ids, units, gain, validation == 1)
        require(row["classification"] == cls and row["eligible"] == eligible)
        ranked.append((-tier, row.get("gain") is None, -row.get("gain", 0),
                       row.get("cost") is None, row.get("cost", 0), key))
    require(seen == {"current"} | set(plans) | set(excluded)
            and ranked == sorted(ranked) and report["best"] == rows[0]["id"])

    def sign(value):
        return 1 if value > 1e-6 else -1 if value < -1e-6 else 0

    expected_edges = {}
    for src, (ids, units, gain, valid) in nodes.items():
        for dst, (ids2, units2, gain2, valid2) in nodes.items():
            added = set(ids2) - set(ids)
            if len(ids2) != len(ids) + 1 or not set(ids) <= set(ids2):
                continue
            item = next(iter(added))
            cost = (units2 - units) / CHAOS_SCALE
            edge = {"from": src, "to": dst, "added": item, "cost": cost,
                    "remaining": (cap - units2) / CHAOS_SCALE, "known": 0, "validated": 0}
            if gain is not None and gain2 is not None:
                delta = gain2 - gain
                rate = delta / cost
                if finite_number(delta) and finite_number(rate):
                    edge.update(known=1, validated=int(valid and valid2), gain=delta,
                                perChaos=rate, returnStatus=sign(delta))
                    single = nodes[item][2]
                    if single is not None and finite_number(delta - single):
                        edge.update(standaloneGain=single, interaction=delta - single,
                                    interactionStatus=sign(delta - single))
                    if units:
                        prior = gain / (units / CHAOS_SCALE)
                        if finite_number(prior) and finite_number(rate - prior):
                            edge.update(priorAverage=prior, efficiencyChange=rate-prior,
                                        efficiencyStatus=sign(rate-prior))
            expected_edges[src, dst] = edge
    edges = report["marginal"]
    require(isinstance(edges, list) and len(edges) == len(expected_edges))
    edge_seen = set()
    for edge in edges:
        require(isinstance(edge, dict) and isinstance(edge.get("from"), str) and isinstance(edge.get("to"), str))
        key = (edge["from"], edge["to"])
        require(key in expected_edges and key not in edge_seen)
        edge_seen.add(key)
        expected = expected_edges[key]
        require(set(edge) == set(expected))
        for k, v in expected.items():
            if isinstance(v, str):
                require(edge[k] == v)
            elif k in {"cost", "remaining"}:
                require(chaos_units(edge[k]) == chaos_units(v))
            elif type(v) is int and k in {"known", "validated", "returnStatus", "interactionStatus", "efficiencyStatus"}:
                require(type(edge[k]) is int and edge[k] == v)
            else:
                require(budget_close(edge[k], v))
    def frontier(validated):
        available = [(key, units, gain) for key, (_, units, gain, valid) in nodes.items()
                     if gain is not None and (not validated or valid)]
        return [key for key, units, gain in sorted(available, key=lambda x: (x[1], -x[2], x[0]))
                if not any(u <= units and g >= gain and (u < units or g > gain) for _, u, g in available)]
    require(report["rawFrontier"] == frontier(False) and report["validatedFrontier"] == frontier(True))
    return report


# Independent bounded progression request and response validation. Native
# performance is supplied by PoB; the mailbox reconstructs the route policy.
def progression_plan(job, league, level, budget):
    def integer(v, lo, hi):
        return type(v) is int and lo <= v <= hi

    def ident(v, n=32):
        return isinstance(v, str) and len(v) <= n and ID.fullmatch(v) and v != "reference"

    def fields(v, keys):
        return isinstance(v, dict) and set(v) == keys

    def array(v, lo, hi):
        return isinstance(v, list) and lo <= len(v) <= hi

    def fail():
        raise BridgeError("Invalid progression request or local approval.")

    if not fields(job, {"version", "kind", "id", "league", "expectedLevel",
                        "expectedPointsUsed", "targetLevel", "maxChaos", "actions", "routes"}):
        fail()
    start, end, cap = job["expectedLevel"], job["targetLevel"], job["maxChaos"]
    if (not integer(job["version"], 1, 1) or job["kind"] != "progression"
            or not isinstance(job["id"], str) or not ID.fullmatch(job["id"])
            or job["league"] != league or not isinstance(league, str) or not 1 <= len(league.encode("utf-8")) <= 100
            or not integer(start, 1, 99) or not integer(end, start + 1, min(100, start + 6, level))
            or not integer(job["expectedPointsUsed"], 0, 300)
            or not integer(cap, 1, min(budget, 10000))
            or not array(job["actions"], 1, 6) or not array(job["routes"], 1, 8)):
        fail()
    catalog, slots, nodes = {}, set(), set()
    gems = 0
    for a in job["actions"]:
        if (not isinstance(a, dict) or not ident(a.get("id")) or a["id"] in catalog
                or not integer(a.get("earliest"), start + 1, end)):
            fail()
        keys = {"id", "kind", "earliest"}
        if a.get("kind") == "item":
            keys |= {"slot", "currency", "itemText", "requiredLevel"}
            if a.get("currency") == "chaos":
                keys.add("amount")
            elif a.get("currency") != "unknown":
                fail()
            if (not fields(a, keys) or not isinstance(a["slot"], str)
                    or a["slot"] not in COMBINATION_SLOTS or a["slot"] in slots or len(slots) >= 3
                    or not integer(a["requiredLevel"], 0, 100)):
                fail()
            raw = a["itemText"]
            try:
                valid = isinstance(raw, str) and 1 <= len(raw.encode("utf-8")) <= 4096 and "\x00" not in raw
            except UnicodeError:
                valid = False
            if not valid or (a["currency"] == "chaos" and chaos_units(a["amount"]) <= 0):
                fail()
            slots.add(a["slot"])
        elif a.get("kind") == "passive":
            if (not fields(a, keys | {"nodeId"}) or not integer(a["nodeId"], 1, 2147483647)
                    or a["nodeId"] in nodes):
                fail()
            nodes.add(a["nodeId"])
        elif a.get("kind") == "natural_gem":
            if (not fields(a, keys | {"groupIndex", "gemIndex", "expectedGemId", "level", "quality"})
                    or gems or not integer(a["groupIndex"], 1, 100) or not integer(a["gemIndex"], 1, 20)
                    or not isinstance(a["expectedGemId"], str)
                    or not re.fullmatch(r"[A-Za-z0-9_ /-]{1,128}", a["expectedGemId"])
                    or not integer(a["level"], 1, 100) or not integer(a["quality"], 0, 20)):
                fail()
            gems += 1
        else:
            fail()
        catalog[a["id"]] = a
    planned = {(n, "reference") for n in range(start + 1, end + 1)}
    seen, used = set(), set()
    for route in job["routes"]:
        if (not fields(route, {"id", "checkpoints"}) or not ident(route["id"]) or route["id"] in seen
                or not array(route["checkpoints"], end - start, end - start)):
            fail()
        seen.add(route["id"])
        selected = set()
        for n, c in enumerate(route["checkpoints"], start + 1):
            if not fields(c, {"level", "actions"}) or not integer(c["level"], n, n) or not array(c["actions"], 0, 6):
                fail()
            planned.add((n, "+".join(sorted(selected)) or "reference"))
            for name in c["actions"]:
                if not isinstance(name, str) or name not in catalog or name in selected:
                    fail()
                selected.add(name)
                used.add(name)
                planned.add((n, "+".join(sorted(selected))))
    if used != set(catalog) or len(planned) > 24:
        fail()
    try:
        if len(json.dumps(job, indent=2, allow_nan=False).encode("utf-8")) > MAX_REQUEST:
            fail()
    except (ValueError, UnicodeError):
        fail()
    return sorted(planned, key=lambda x: (x[0], x[1] != "reference", x[1])), catalog


def validate_progression_request(job, league, level, budget):
    progression_plan(job, league, level, budget)
    return job


def progression_expected(job, states, catalog):
    start, end, cap = job["expectedLevel"], job["targetLevel"], job["maxChaos"]
    routes = [{"id": "reference", "checkpoints": [
        {"level": n, "actions": []} for n in range(start + 1, end + 1)]}] + job["routes"]
    rows = []
    for route in routes:
        selected, known, unknown = set(), 0, False
        row = dict(id=route["id"], gate=1, steps=[], checkpoints=[],
                   marketConfirmed=0, recommendationEligible=0)
        scores = []
        def evidence(n):
            key = "+".join(sorted(selected)) or "reference"
            s = states[n, key]
            return key, s.get("score"), s["gate"]
        def account():
            remaining = cap * CHAOS_SCALE - known
            return (None if unknown else known / CHAOS_SCALE,
                    None if unknown else remaining / CHAOS_SCALE,
                    0 if remaining < 0 else -1 if unknown else 1)
        def compact(v):
            return {k: x for k, x in v.items() if x is not None}
        for c in route["checkpoints"]:
            n = c["level"]
            _, before, g = evidence(n)
            row["gate"] = budget_evidence([row["gate"], states[n, "reference"]["gate"], g])
            for name in c["actions"]:
                a = catalog[name]
                if a["kind"] == "item":
                    if a["currency"] == "chaos":
                        known += chaos_units(a["amount"])
                    else:
                        unknown = True
                selected.add(name)
                _, after, g = evidence(n)
                cost, remaining, affordable = account()
                row["gate"] = budget_evidence([row["gate"], int(n >= a["earliest"]), g, affordable])
                row["steps"].append(compact(dict(id=name, level=n, gate=row["gate"], nativeGate=g,
                    totalCost=cost, remaining=remaining, affordable=affordable, score=after,
                    delta=after-before if after is not None and before is not None else None)))
                before = after
            key, score, g = evidence(n)
            row["gate"] = budget_evidence([row["gate"], g])
            row["checkpoints"].append(compact(dict(level=n, key=key, score=score, gate=row["gate"])))
            scores.append(score)
        row["totalCost"], row["remaining"], row["affordable"] = account()
        row["finalScore"] = scores[-1]
        row["earlyScore"] = sum(scores[:-1]) / max(1, len(scores)-1) if all(x is not None for x in scores) else None
        row["actionCount"] = len(row["steps"])
        row["scenarioEligible"] = int(row["gate"] == 1 and row["finalScore"] is not None and row["finalScore"] > 1e-6)
        row["tier"] = 4 if row["scenarioEligible"] else 3 if row["id"] == "reference" else 2 if row["gate"] == -1 else 1 if row["gate"] == 1 else 0
        rows.append(row)
    def order(row):
        return (-row["tier"], row["finalScore"] is None, -(row["finalScore"] or 0),
                row["totalCost"] is None, row["totalCost"] or 0, row["earlyScore"] is None,
                -(row["earlyScore"] or 0), row["actionCount"], row["id"])
    rows.sort(key=order)
    for i, row in enumerate(rows, 1):
        row["rank"], row["frontier"] = i, 0
        if row["gate"] == 1 and (row["scenarioEligible"] or row["id"] == "reference"):
            row["frontier"] = 1
            for other in rows:
                if (other is not row and other["gate"] == 1 and (other["scenarioEligible"] or other["id"] == "reference")
                        and other["finalScore"] >= row["finalScore"] and other["totalCost"] <= row["totalCost"]
                        and other["earlyScore"] >= row["earlyScore"]
                        and (other["finalScore"] > row["finalScore"] or other["totalCost"] < row["totalCost"]
                             or other["earlyScore"] > row["earlyScore"])):
                    row["frontier"] = 0
                    break
    return dict(rows=[{k: v for k, v in row.items() if v is not None} for row in rows],
                eligible=sum(r["scenarioEligible"] for r in rows), best=rows[0]["id"],
                marketConfirmed=0, recommendationEligible=0)


def validate_progression_report(report, job):
    def fail():
        raise BridgeError("Invalid offline progression result.")

    header = {"version", "kind", "id", "league", "generatedAt", "status"}
    if (not isinstance(report, dict) or type(report.get("version")) is not int
            or report["version"] != 1 or any(report.get(k) != job[k] for k in ("kind", "id", "league"))
            or type(report.get("generatedAt")) is not int or report["generatedAt"] <= 0):
        fail()
    if report.get("status") == "error":
        if set(report) != header | {"reason"} or report["reason"] != "offline calculation unavailable":
            fail()
        return report
    context = {"expectedLevel", "expectedPointsUsed", "targetLevel", "maxChaos"}
    if (report.get("status") != "ok" or set(report) != header | context | {"preservation", "states", "roadmaps"}
            or any(type(report[k]) is not int or report[k] != job[k] for k in context)
            or type(report["preservation"]) is not int or report["preservation"] != 7):
        fail()
    plan, catalog = progression_plan(job, job["league"], 100, 10000)
    metrics = ("CombinedDPS", "TotalEHP", "Life", "Mana", "LifeReserved", "ManaReserved",
               "LifeUnreserved", "ManaUnreserved")
    gates = ("compat", "resources", "structure", "coverage", "levelGate", "pointsMet", "gemMet", "referenceGate")
    core = {"key", "level", "gate", "preservation", "available"}
    states = {}
    if not isinstance(report["states"], list) or len(report["states"]) != len(plan):
        fail()
    for (n, key), s in zip(plan, report["states"]):
        if (not isinstance(s, dict) or s.get("key") != key or type(s.get("level")) is not int or s["level"] != n
                or type(s.get("preservation")) is not int or s["preservation"] != 7
                or type(s.get("gate")) is not int or s["gate"] not in (-1, 0, 1)
                or type(s.get("available")) is not int or s["available"] not in (0, 1)):
            fail()
        if not s["available"]:
            if set(s) != core or s["gate"] != -1:
                fail()
        else:
            if (set(s) != core | set(metrics) | set(gates) | {"score", "skillCount", "calculatedCount"}
                    or any(not finite_number(s[k]) for k in (*metrics, "score"))
                    or any(type(s[k]) is not int or s[k] not in (-1, 0, 1) for k in gates)
                    or any(type(s[k]) is not int or not 0 <= s[k] <= 1000 for k in ("skillCount", "calculatedCount"))):
                fail()
            ref = s if key == "reference" else states[n, "reference"]
            if not ref["available"] or s["referenceGate"] != (1 if key == "reference" else ref["gate"]):
                fail()
            if any(ref[k] <= 0 or s[k] < 0 for k in metrics[:3]):
                fail()
            expected_score = ((s["CombinedDPS"]/ref["CombinedDPS"] + s["TotalEHP"]/ref["TotalEHP"]
                               + 0.5*s["Life"]/ref["Life"])/2.5 - 1)*100
            if not budget_close(s["score"], expected_score) or (key == "reference" and s["score"] != 0):
                fail()
            coverage = int(s["skillCount"] > 0 and s["calculatedCount"] == s["skillCount"]
                           and s["skillCount"] == ref["skillCount"])
            if s["coverage"] != coverage or s["gate"] != budget_evidence([s[k] for k in gates]):
                fail()
        states[n, key] = s
    expected = progression_expected(job, states, catalog)
    def same(actual, wanted):
        if isinstance(wanted, dict):
            return isinstance(actual, dict) and set(actual) == set(wanted) and all(same(actual[k], v) for k, v in wanted.items())
        if isinstance(wanted, list):
            return isinstance(actual, list) and len(actual) == len(wanted) and all(same(a, w) for a, w in zip(actual, wanted))
        if type(wanted) is int:
            return type(actual) is int and actual == wanted
        if type(wanted) is float:
            return budget_close(actual, wanted)
        return type(actual) is type(wanted) and actual == wanted
    if not same(report["roadmaps"], expected):
        fail()
    return report


def validate_request(job, league, level, budget):
    if isinstance(job, dict) and job.get("kind") == "assessment":
        from ai_build_assessment import validate_request as validate_assessment
        return validate_assessment(job, league, level)
    if isinstance(job, dict) and job.get("kind") == "progression":
        return validate_progression_request(job, league, level, budget)
    if isinstance(job, dict) and job.get("kind") == "budget":
        return validate_budget_request(job, league, budget)
    if isinstance(job, dict) and job.get("kind") == "reservation":
        return validate_reservation_request(job, league)
    if isinstance(job, dict) and job.get("kind") == "gem":
        return validate_gem_request(job, league)
    if isinstance(job, dict) and job.get("kind") == "passive":
        return validate_passive_request(job, league)
    if isinstance(job, dict) and job.get("kind") == "combination":
        return validate_combination_request(job, league, budget)
    if isinstance(job, dict) and job.get("kind") == "analysis":
        if set(job) != {"version", "kind", "id", "league"}:
            raise BridgeError("Invalid offline analysis request fields.")
        if type(job["version"]) is not int or job["version"] != 1:
            raise BridgeError("Unsupported analysis request version.")
        if not isinstance(job["id"], str) or not ID.fullmatch(job["id"]):
            raise BridgeError("Invalid analysis request ID.")
        if job["league"] != league:
            raise BridgeError("Analysis league mismatch.")
        return job
    if not isinstance(job, dict) or set(job) - {"version", "id", "slot", "league", "maxChaos", "maxLevel", "minResistance"}:
        raise BridgeError("Invalid request fields.")
    if type(job.get("version")) is not int or job["version"] != 1:
        raise BridgeError("Unsupported request version.")
    if not isinstance(job.get("id"), str) or not ID.fullmatch(job["id"]):
        raise BridgeError("Invalid request ID.")
    if not isinstance(job.get("slot"), str) or job["slot"] not in SLOTS or job.get("league") != league:
        raise BridgeError("Unsupported slot or league mismatch.")
    if type(job.get("maxChaos")) is not int or not 1 <= job["maxChaos"] <= budget:
        raise BridgeError("Request exceeds locally approved chaos budget.")
    if type(job.get("maxLevel")) is not int or not 1 <= job["maxLevel"] <= level:
        raise BridgeError("Request exceeds locally approved level.")
    minimums = job.get("minResistance", {})
    if not isinstance(minimums, dict) or set(minimums) - ELEMENTS:
        raise BridgeError("Invalid resistance filters.")
    if any(type(v) is not int or not 0 <= v <= 200 for v in minimums.values()):
        raise BridgeError("Invalid resistance amount.")
    return job

def read_local(path, limit):
    with path.open("rb") as stream:
        data = stream.read(limit + 1)
    if len(data) > limit:
        raise BridgeError("Local JSON file too large.")
    try:
        return json.loads(data)
    except ValueError:
        raise BridgeError("Local JSON is invalid; check PoB output.") from None

def atomic_write(path, obj):
    temporary = path.with_suffix(".mailbox.tmp")
    temporary.write_text(json.dumps(obj, indent=2, allow_nan=False), encoding="utf-8")
    os.replace(temporary, path)

SKILL_RESOURCE_STATS = {
    "ManaCost", "ManaPerSecondCost", "ManaPercentCost", "ManaPercentPerSecondCost",
    "LifeCost", "LifePerSecondCost", "LifePercentCost", "LifePercentPerSecondCost",
    "ESCost", "ESPerSecondCost", "RageCost", "RagePerSecondCost", "SoulCost",
    "ManaCostPayablePool", "Speed", "Cooldown", "GemLevel",
}


def validate_skill_resources(report):
    # Old analysis reports remain valid; new ones must supply both fields.
    if "skills" not in report and "skillCount" not in report:
        return
    rows, count = report.get("skills"), report.get("skillCount")
    if type(count) is not int or count < 0 or not isinstance(rows, list) or len(rows) != min(count, 100):
        raise BridgeError("Invalid skill resource count.")
    for row in rows:
        if not isinstance(row, dict) or set(row) - {"name", "main", "calculated", "triggered", "movement", "stats"}:
            raise BridgeError("Unexpected skill resource fields.")
        if not isinstance(row.get("name"), str) or not 1 <= len(row["name"]) <= 256:
            raise BridgeError("Invalid skill name.")
        for key in ("main", "calculated", "triggered", "movement"):
            if key in ("main", "calculated") or key in row:
                if type(row.get(key)) is not int or row[key] not in (0, 1):
                    raise BridgeError("Invalid skill resource flag.")
        stats = row.get("stats")
        if not isinstance(stats, dict) or set(stats) - SKILL_RESOURCE_STATS or any(
            type(v) not in (int, float) or not math.isfinite(v) for v in stats.values()
        ):
            raise BridgeError("Invalid skill resource statistics.")
        if row["calculated"] == 0 and (stats or "triggered" in row or "movement" in row):
            raise BridgeError("Uncalculated skill has resource data.")


def validate_combination_report(report, job):
    common = {"version", "kind", "id", "league", "generatedAt", "status"}
    if not isinstance(report, dict) or type(report.get("version")) is not int or any(
        report.get(k) != job[k] for k in ("version", "kind", "id", "league")
    ):
        raise BridgeError("Combination result does not match request.")
    if type(report.get("generatedAt")) is not int or report["generatedAt"] <= 0:
        raise BridgeError("Invalid combination timestamp.")
    if report.get("status") == "error":
        if set(report) != common | {"reason"} or report["reason"] != "offline calculation unavailable":
            raise BridgeError("Invalid combination error.")
        return report
    if report.get("status") != "ok" or set(report) != common | {"baseline", "combinations"}:
        raise BridgeError("Invalid combination result fields.")
    baseline = report["baseline"]
    if not isinstance(baseline, dict) or not baseline or not all(finite_number(v) for v in baseline.values()):
        raise BridgeError("Invalid combination baseline.")
    if type(baseline.get("CharacterLevel")) is not int or not 1 <= baseline["CharacterLevel"] <= 100:
        raise BridgeError("Invalid combination character level.")
    if baseline.get("AICombinationEquipmentUnchanged") != 1:
        raise BridgeError("Combination equipment preservation not confirmed.")
    expected = {r["id"]: currency_account(job["maxChaos"], r["items"])[0] for r in job["combinations"]}
    rows = report["combinations"]
    if not isinstance(rows, list) or len(rows) != len(expected):
        raise BridgeError("Invalid combination result count.")
    seen, rejected = set(), False
    previous_rank = None
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("id"), str):
            raise BridgeError("Invalid combination result row.")
        key = row["id"]
        if key not in expected or key in seen or chaos_units(row.get("amount")) != expected[key]:
            raise BridgeError("Combination result identity or price mismatch.")
        seen.add(key)
        if row.get("status") == "rejected":
            if set(row) != {"id", "amount", "status", "reason"} or row["reason"] != "combination unavailable":
                raise BridgeError("Invalid rejected combination.")
            rejected = True
        elif row.get("status") == "evaluated":
            if rejected or set(row) != {"id", "amount", "status", "score", "stats", "validationRank"}:
                raise BridgeError("Invalid evaluated combination.")
            stats = row["stats"]
            if not finite_number(row["score"]) or not isinstance(stats, dict) or not stats or not all(
                finite_number(v) for v in stats.values()
            ):
                raise BridgeError("Invalid combination statistics.")
            hard, resource = row["validationRank"], stats.get("AIResourceScenarioRank")
            if type(hard) is not int or hard not in (0, 1, 2) or type(resource) is not int or resource not in (0, 1, 2):
                raise BridgeError("Invalid combination ranking.")
            rank = (hard, resource, row["score"], -row["amount"])
            if previous_rank is not None and rank > previous_rank:
                raise BridgeError("Combination ranking order mismatch.")
            previous_rank = rank
        else:
            raise BridgeError("Unknown combination status.")
    return report


def validate_passive_report(report, job):
    common = {"version", "kind", "id", "league", "generatedAt", "status"}
    if not isinstance(report, dict) or type(report.get("version")) is not int or any(
        report.get(k) != job[k] for k in ("version", "kind", "id", "league")
    ):
        raise BridgeError("Passive result does not match request.")
    if type(report.get("generatedAt")) is not int or report["generatedAt"] <= 0:
        raise BridgeError("Invalid passive timestamp.")
    if report.get("status") == "error":
        if set(report) != common | {"reason"} or report["reason"] != "offline calculation unavailable":
            raise BridgeError("Invalid passive error.")
        return report
    if report.get("status") != "ok" or set(report) != common | {"baseline", "candidates"}:
        raise BridgeError("Invalid passive result fields.")
    baseline = report["baseline"]
    if not isinstance(baseline, dict) or not baseline or not all(finite_number(v) for v in baseline.values()):
        raise BridgeError("Invalid passive baseline.")
    used, ceiling = baseline.get("AIPassivePointsUsed"), baseline.get("AIPassivePointCeiling")
    if (type(used) is not int or used != job["expectedPointsUsed"] or
            type(ceiling) is not int or not used <= ceiling <= 300 or
            job["confirmedFree"] > ceiling - used or
            type(baseline.get("CharacterLevel")) is not int or baseline["CharacterLevel"] != job["expectedLevel"] or
            type(baseline.get("AIPassivePreservationCategories")) is not int or baseline["AIPassivePreservationCategories"] != 7):
        raise BridgeError("Passive baseline or preservation mismatch.")
    expected = {r["id"]: (len(r["add"]), len(r["remove"])) for r in job["candidates"]}
    expected["reference"] = (0, 0)
    rows = report["candidates"]
    if not isinstance(rows, list) or len(rows) != len(expected):
        raise BridgeError("Invalid passive result count.")
    seen, rejected, rank = set(), False, 0
    previous_key = None
    evaluated = []
    reference = None
    hard_fields = ("AttributeRequirementsMet", "ElementalResistanceCapsMet", "MainSkillManaAffordable",
                   "AISocketRequirementsMet", "AIPassiveItemsMet", "AIPassiveSkillsMet",
                   "AIPassiveMainSkillMet", "AIPassiveMainLifeAffordable")
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("id"), str):
            raise BridgeError("Invalid passive result row.")
        key = row["id"]
        if key not in expected or key in seen:
            raise BridgeError("Passive result identity mismatch.")
        seen.add(key)
        if row.get("status") == "rejected":
            if (key == "reference" or set(row) != {"id", "status", "reason", "code"} or
                    row["reason"] != "passive unavailable" or type(row["code"]) is not int or
                    row["code"] not in {5, 10, 11, 12, 13, 14, 15, 17, 99}):
                raise BridgeError("Invalid rejected passive candidate.")
            rejected = True
            continue
        fields = {"id", "status", "stats", "pointsAdded", "refundsRequired", "pointsAfter"}
        if rejected or row.get("status") != "evaluated" or set(row) not in (fields, fields | {"score"}):
            raise BridgeError("Invalid evaluated passive candidate.")
        adds, refunds = expected[key]
        for field, value in (("pointsAdded", adds), ("refundsRequired", refunds),
                             ("pointsAfter", used + adds - refunds)):
            if type(row[field]) is not int or row[field] != value:
                raise BridgeError("Passive point accounting mismatch.")
        if refunds > job["refundBudget"] or adds > job["confirmedFree"] + refunds or not 0 <= row["pointsAfter"] <= ceiling:
            raise BridgeError("Passive result exceeds point allowance.")
        stats = row["stats"]
        if not isinstance(stats, dict) or not stats or not all(finite_number(v) for v in stats.values()):
            raise BridgeError("Invalid passive statistics.")
        if key != "reference" and stats.get("AIPassivePreservationCategories") != 7:
            raise BridgeError("Candidate preservation not confirmed.")
        hard, resource = stats.get("AIPassiveCompatibility"), stats.get("AIPassiveResourceStatus")
        known, eligible = stats.get("AIPassiveScoreKnown"), stats.get("AIPassiveRecommendationEligible")
        if (type(hard) is not int or hard not in (-1, 0, 1) or
                type(resource) is not int or resource not in (-1, 0, 1) or
                type(known) is not int or known not in (0, 1) or
                type(eligible) is not int or eligible not in (0, 1)):
            raise BridgeError("Invalid passive validation flags.")
        flags = [stats.get(k, -1) for k in hard_fields]
        if any(type(v) is not int or v not in (-1, 0, 1) for v in flags):
            raise BridgeError("Invalid passive compatibility evidence.")
        expected_hard = 0 if 0 in flags else 1 if all(v == 1 for v in flags) else -1
        margins = [stats.get(k) for k in ("AIManaFullPoolBurstMargin", "AIManaAllRatesCombatMargin",
                                          "AIRecoveryLifeAllRatesCombatMargin")]
        complete = [stats.get(k, 0) for k in ("AIResourceManaComplete", "AIResourceLifeComplete")]
        if any(type(v) is not int or v not in (0, 1) for v in complete):
            raise BridgeError("Invalid passive resource evidence.")
        expected_resource = (0 if any(v is not None and v < 0 for v in margins) else
                             1 if all(v is not None for v in margins) and complete == [1, 1] else -1)
        if hard != expected_hard or resource != expected_resource:
            raise BridgeError("Passive validation evidence mismatch.")
        score = row.get("score")
        if (known == 1 and (not finite_number(score) or stats.get("AIPassiveWeightedGain") != score)) or (
            known == 0 and ("score" in row or "AIPassiveWeightedGain" in stats)
        ):
            raise BridgeError("Passive score mismatch.")
        if key == "reference" and (eligible != 0 or (known == 1 and score != 0)):
            raise BridgeError("Invalid passive reference.")
        if eligible and (hard != 1 or resource != 1 or known != 1 or score <= 1e-6):
            raise BridgeError("Invalid passive recommendation.")
        changes = adds + refunds
        efficiency = stats.get("AIPassiveGainPerChange")
        if known and changes:
            if not finite_number(efficiency) or not math.isclose(efficiency, score / changes, rel_tol=1e-9, abs_tol=1e-9):
                raise BridgeError("Passive efficiency mismatch.")
        elif "AIPassiveGainPerChange" in stats:
            raise BridgeError("Unexpected passive efficiency.")
        if key == "reference":
            reference = (hard, resource)
            for stat in ("CombinedDPS", "TotalEHP", "Life", "Mana", "ManaUnreserved"):
                if stat in baseline and stats.get(stat) != baseline[stat]:
                    raise BridgeError("Passive reference statistics mismatch.")
        evaluated.append((key, hard, resource, known, score, eligible))
        rank += 1
        if type(stats.get("AIPassiveRank")) is not int or stats["AIPassiveRank"] != rank:
            raise BridgeError("Passive rank mismatch.")
        tier = {1: 2, -1: 1, 0: 0}
        sort_key = (-tier[hard], -tier[resource], -known, -(score or 0), adds + refunds, refunds, key)
        if previous_key is not None and sort_key < previous_key:
            raise BridgeError("Passive ranking order mismatch.")
        previous_key = sort_key
    if reference is None:
        raise BridgeError("Missing passive reference.")
    for key, hard, resource, known, score, eligible in evaluated:
        expected_eligible = int(key != "reference" and known == 1 and score > 1e-6 and
                                reference[0] == 1 and reference[1] != -1 and hard == 1 and resource == 1)
        if eligible != expected_eligible:
            raise BridgeError("Passive recommendation evidence mismatch.")
    return report


def validate_gem_report(report, job):
    common = {"version", "kind", "id", "league", "generatedAt", "status"}
    if (not isinstance(report, dict) or type(report.get("version")) is not int
            or any(report.get(k) != job[k] for k in ("version", "kind", "id", "league"))
            or type(report.get("generatedAt")) is not int or report["generatedAt"] <= 0):
        raise BridgeError("Gem result identity or timestamp mismatch.")
    if report.get("status") == "error":
        if set(report) != common | {"reason"} or report["reason"] != "offline calculation unavailable":
            raise BridgeError("Invalid gem error.")
        return report
    if report.get("status") != "ok" or set(report) != common | {"baseline", "candidates"}:
        raise BridgeError("Invalid gem result fields.")

    def numeric_map(value):
        return isinstance(value, dict) and bool(value) and all(finite_number(v) for v in value.values())

    def flag(stats, key, allowed=(-1, 0, 1), default=-1):
        v = stats.get(key, default)
        if type(v) is not int or v not in allowed:
            raise BridgeError("Invalid gem evidence flag: " + key)
        return v

    def aggregate(values):
        return 0 if 0 in values else 1 if all(v == 1 for v in values) else -1

    def near(a, b):
        return finite_number(a) and finite_number(b) and math.isclose(a, b, rel_tol=1e-9, abs_tol=1e-8)

    baseline = report["baseline"]
    if (not numeric_map(baseline) or type(baseline.get("CharacterLevel")) is not int
            or baseline["CharacterLevel"] != job["expectedLevel"]
            or type(baseline.get("AIGemPreservationCategories")) is not int
            or baseline["AIGemPreservationCategories"] != 7):
        raise BridgeError("Gem baseline or preservation mismatch.")
    expected = {r["id"]: len(r["changes"]) for r in job["candidates"]}
    expected["reference"] = 0
    rows = report["candidates"]
    if not isinstance(rows, list) or len(rows) != len(expected):
        raise BridgeError("Invalid gem result count.")
    seen, evaluated, rejected, previous, reference = set(), [], False, None, None
    tier = {1: 2, -1: 1, 0: 0}
    weighted = ("CombinedDPS", "TotalEHP", "Life")
    deltas = weighted + ("LifeUnreserved", "ManaUnreserved")
    for row in rows:
        if (not isinstance(row, dict) or not isinstance(row.get("id"), str)
                or row["id"] not in expected or row["id"] in seen):
            raise BridgeError("Gem result identity mismatch.")
        key = row["id"]
        seen.add(key)
        if row.get("status") == "rejected":
            if (key == "reference" or set(row) != {"id", "status", "reason", "code", "preservationCategories"}
                    or row["reason"] != "gem unavailable" or type(row["code"]) is not int
                    or row["code"] not in {5, 11, 12, 13, 14, 15, 16, 21, 99}
                    or type(row["preservationCategories"]) is not int or row["preservationCategories"] != 7):
                raise BridgeError("Invalid rejected gem candidate.")
            rejected = True
            continue
        fields = {"id", "status", "stats", "changes"}
        if (rejected or row.get("status") != "evaluated" or set(row) not in (fields, fields | {"score"})
                or type(row["changes"]) is not int or row["changes"] != expected[key]
                or not numeric_map(row["stats"])):
            raise BridgeError("Invalid evaluated gem candidate.")
        stats = row["stats"]
        if (flag(stats, "AIGemPreservationMet") != 1
                or type(stats.get("AIGemPreservationCategories")) is not int
                or stats["AIGemPreservationCategories"] != 7
                or type(stats.get("AIGemChanges")) is not int or stats["AIGemChanges"] != row["changes"]):
            raise BridgeError("Gem candidate preservation or change count mismatch.")
        requirements = aggregate([flag(stats, k) for k in (
            "AIGemAttributesMet", "AIGemSocketsMet", "AIGemSupportsMet", "AIGemActiveSkillsMet", "AIGemTriggersMet")])
        if flag(stats, "AIGemRequirementsMet") != requirements:
            raise BridgeError("Gem requirement evidence mismatch.")
        hard = aggregate([requirements] + [flag(stats, k) for k in (
            "AttributeRequirementsMet", "ElementalResistanceCapsMet", "AIGemItemsMet", "AIGemMainSkillMet")])
        if flag(stats, "AIGemCompatibility") != hard:
            raise BridgeError("Gem compatibility mismatch.")
        activation = flag(stats, "AIGemResourceActivationMet")
        reservation = flag(stats, "AIGemResourceReservationMet")
        margins = [stats.get(k) for k in ("AIManaFullPoolBurstMargin", "AIManaAllRatesCombatMargin",
                                           "AIRecoveryLifeAllRatesCombatMargin")]
        complete = [flag(stats, k, (0, 1), 0) for k in ("AIResourceManaComplete", "AIResourceLifeComplete")]
        life_burst = stats.get("AIGemResourceLifeBurstMargin")
        count, calculated = stats.get("AIResourceSkillCount"), stats.get("AIResourceCalculatedCount")
        for n in (count, calculated):
            if n is not None and (type(n) is not int or n < 0):
                raise BridgeError("Invalid gem resource skill count.")
        resource = (0 if activation == 0 or reservation == 0 or any(v is not None and v < 0 for v in margins)
                    or (life_burst is not None and life_burst <= 0) else
                    1 if activation == reservation == 1 and all(v is not None for v in margins)
                    and complete == [1, 1] and life_burst is not None and count is not None
                    and 1 <= count <= 24 and calculated == count else -1)
        if flag(stats, "AIGemResourceStatus") != resource:
            raise BridgeError("Gem resource evidence mismatch.")
        if activation == 1 and (stats.get("AIGemResourceUnaffordableSkills") != 0
                                or stats.get("AIGemResourceUnsupportedCosts") != 0):
            raise BridgeError("Gem activation evidence mismatch.")
        if reservation == 1:
            for pool in ("Life", "Mana"):
                total, free, reserved = stats.get(pool), stats.get(pool + "Unreserved"), stats.get("AIGemResource" + pool + "Reserved")
                if not all(finite_number(v) for v in (total, free, reserved)) or min(total, free, reserved) < 0:
                    raise BridgeError("Invalid gem reservation pools.")
                if abs(total-free-reserved) > 1e-6 * max(1, total) or (pool == "Life" and free <= 0):
                    raise BridgeError("Gem reservation accounting mismatch.")
        known = flag(stats, "AIGemScoreKnown", (0, 1))
        eligible = flag(stats, "AIGemRecommendationEligible", (0, 1))
        score = row.get("score")
        if ((known and (not finite_number(score) or not near(score, stats.get("AIGemWeightedGain"))))
                or (not known and ("score" in row or "AIGemWeightedGain" in stats))):
            raise BridgeError("Gem score mismatch.")
        if known and row["changes"]:
            if not near(stats.get("AIGemGainPerChange"), score / row["changes"]):
                raise BridgeError("Gem gain per change mismatch.")
        elif "AIGemGainPerChange" in stats:
            raise BridgeError("Unexpected gem gain per change.")
        if key == "reference":
            if eligible or (known and score != 0):
                raise BridgeError("Invalid gem reference.")
            for stat in weighted + ("Mana", "ManaUnreserved", "LifeUnreserved", "Str", "Dex", "Int",
                                     "FireResist", "ColdResist", "LightningResist", "ChaosResist", "ManaCost"):
                if stat not in baseline or not near(stats.get(stat), baseline[stat]):
                    raise BridgeError("Gem reference statistics mismatch.")
            reference = (hard, resource, known, stats)
        for stat in deltas:
            if stat in baseline and stat in stats:
                if not near(stats.get("AIGemDelta" + stat), stats[stat]-baseline[stat]):
                    raise BridgeError("Gem delta mismatch.")
            elif "AIGemDelta" + stat in stats:
                raise BridgeError("Unexpected gem delta.")
        evaluated.append((key, hard, resource, known, score, eligible, stats))
        if type(stats.get("AIGemRank")) is not int or stats["AIGemRank"] != len(evaluated):
            raise BridgeError("Gem rank mismatch.")
        sort_key = (-tier[hard], -tier[resource], -known, -(score or 0), row["changes"], key != "reference", key)
        if previous is not None and sort_key < previous:
            raise BridgeError("Gem ranking order mismatch.")
        previous = sort_key
    if reference is None:
        raise BridgeError("Missing gem reference.")
    for key, hard, resource, known, score, eligible, stats in evaluated:
        expected_eligible = int(key != "reference" and known == 1 and score > 1e-6
                                and reference[:3] == (1, 1, 1) and hard == 1 and resource == 1)
        if eligible != expected_eligible:
            raise BridgeError("Gem recommendation evidence mismatch.")
        if known and any(not finite_number(stats.get(k)) or stats[k] < 0 for k in weighted):
            raise BridgeError("Missing gem score inputs.")
    return report


def validate_reservation_report(report, job):
    common = {"version", "kind", "id", "league", "generatedAt", "status"}
    if (not isinstance(report, dict) or type(report.get("version")) is not int
            or any(report.get(k) != job[k] for k in ("version", "kind", "id", "league"))
            or type(report.get("generatedAt")) is not int or report["generatedAt"] <= 0):
        raise BridgeError("Reservation result identity mismatch.")
    if report.get("status") == "error":
        if set(report) != common | {"reason"} or report["reason"] != "offline calculation unavailable":
            raise BridgeError("Invalid reservation error.")
        return report
    if report.get("status") != "ok" or set(report) != common | {"baseline", "candidates"}:
        raise BridgeError("Invalid reservation report fields.")

    def numeric_map(v):
        return isinstance(v, dict) and bool(v) and all(finite_number(n) for n in v.values())

    def flag(s, k, allowed=(-1, 0, 1), default=-1):
        v = s.get(k, default)
        if type(v) is not int or v not in allowed:
            raise BridgeError("Invalid reservation evidence flag: " + k)
        return v

    def aggregate(values):
        return 0 if 0 in values else 1 if all(v == 1 for v in values) else -1

    def near(a, b):
        return finite_number(a) and finite_number(b) and math.isclose(a, b, rel_tol=1e-9, abs_tol=1e-8)

    baseline = report["baseline"]
    if (not numeric_map(baseline) or type(baseline.get("CharacterLevel")) is not int
            or baseline["CharacterLevel"] != job["expectedLevel"]
            or baseline.get("AIReservationPreservationCategories") != 7):
        raise BridgeError("Invalid reservation baseline.")
    expected = {r["id"]: (len(r["changes"]), int("efficiency" in r)) for r in job["candidates"]}
    expected["reference"] = (0, 0)
    rows = report["candidates"]
    if not isinstance(rows, list) or len(rows) != len(expected):
        raise BridgeError("Reservation result count mismatch.")
    seen, evaluated, reference, rejected, previous = set(), [], None, False, None
    tier = {1: 2, -1: 1, 0: 0}
    weighted = ("CombinedDPS", "TotalEHP", "Life")
    deltas = weighted + ("LifeUnreserved", "ManaUnreserved")
    for row in rows:
        if (not isinstance(row, dict) or not isinstance(row.get("id"), str)
                or row["id"] not in expected or row["id"] in seen):
            raise BridgeError("Invalid reservation candidate identity.")
        key = row["id"]
        seen.add(key)
        if row.get("status") == "rejected":
            if (key == "reference" or set(row) != {"id", "status", "reason", "code", "preservationCategories"}
                    or row["reason"] != "reservation unavailable" or type(row["code"]) is not int
                    or row["code"] not in {5, 11, 12, 13, 14, 15, 16, 17, 18, 19, 21, 31, 32, 33, 34, 35, 99}
                    or row["preservationCategories"] != 7):
                raise BridgeError("Invalid rejected reservation candidate.")
            rejected = True
            continue
        fields = {"id", "status", "stats", "changes"}
        edits, hypothetical = expected[key]
        if (rejected or row.get("status") != "evaluated" or set(row) not in (fields, fields | {"score"})
                or type(row["changes"]) is not int or row["changes"] != edits + hypothetical
                or not numeric_map(row["stats"])):
            raise BridgeError("Invalid evaluated reservation candidate.")
        s = row["stats"]
        if (s.get("AIGemChanges") != edits or s.get("AIReservationChanges") != row["changes"]
                or flag(s, "AIReservationHypotheticalModifier", (0, 1)) != hypothetical
                or flag(s, "AIReservationPreservationMet") != 1 or s.get("AIReservationPreservationCategories") != 7):
            raise BridgeError("Reservation change or preservation mismatch.")
        accounts, fits = [], []
        for pool in ("Life", "Mana"):
            prefix = "AIReservation" + pool
            known = flag(s, prefix + "PoolKnown", (0, 1), 0)
            account = aggregate([flag(s, prefix + "ContributionsMet"), flag(s, prefix + "AccountingMet"), 1 if known else -1])
            accounts.append(account)
            raw, free, maximum = (s.get(prefix + n) for n in ("NativeRawReserved", "NativeUnreserved", "Max"))
            over = flag(s, prefix + "Overreserved")
            fit = -1
            if known and all(finite_number(v) for v in (raw, free, maximum)):
                if over == 1 or raw > maximum or free < 0 or (pool == "Life" and free <= 0):
                    fit = 0
                elif over == 0 and maximum > 0 and raw >= 0:
                    fit = 1
                if account == 1 and (not near(maximum, s.get(pool)) or not near(free, maximum - raw)
                        or not near(free, s.get(pool + "Unreserved"))
                        or not near(min(raw, maximum), s.get(prefix + "NativeReserved"))
                        or not near(min(raw, maximum), s.get(pool + "Reserved"))):
                    raise BridgeError("Reservation pool accounting mismatch.")
            fits.append(fit)
        if flag(s, "AIReservationAccountingMet") != aggregate(accounts) or flag(s, "AIReservationPoolFit") != aggregate(fits):
            raise BridgeError("Reservation accounting gate mismatch.")
        requirements = aggregate([flag(s, k) for k in ("AIGemAttributesMet", "AIGemSocketsMet",
                                 "AIGemSupportsMet", "AIGemActiveSkillsMet", "AIGemTriggersMet")])
        if flag(s, "AIGemRequirementsMet") != requirements:
            raise BridgeError("Reservation gem requirements mismatch.")
        hard = aggregate([requirements] + [flag(s, k) for k in ("AttributeRequirementsMet",
                          "ElementalResistanceCapsMet", "AIGemItemsMet", "AIGemMainSkillMet")])
        if flag(s, "AIReservationCompatibilityMet") != hard:
            raise BridgeError("Reservation compatibility mismatch.")
        margins = [s.get(k) for k in ("AIManaFullPoolBurstMargin", "AIManaAllRatesCombatMargin", "AIRecoveryLifeAllRatesCombatMargin")]
        life = s.get("AIGemResourceLifeBurstMargin")
        activation, reservation = flag(s, "AIGemResourceActivationMet"), flag(s, "AIGemResourceReservationMet")
        count, calculated = s.get("AIResourceSkillCount"), s.get("AIResourceCalculatedCount")
        complete = [flag(s, k, (0, 1), 0) for k in ("AIResourceManaComplete", "AIResourceLifeComplete")]
        resource = (0 if activation == 0 or reservation == 0 or any(v is not None and v < 0 for v in margins)
                    or (life is not None and life <= 0) else
                    1 if activation == reservation == 1 and all(v is not None for v in margins)
                    and life is not None and complete == [1, 1] and type(count) is int
                    and 1 <= count <= 24 and calculated == count else -1)
        if flag(s, "AIReservationSustainabilityMet") != resource:
            raise BridgeError("Reservation sustainability mismatch.")
        if activation == 1 and (s.get("AIGemResourceUnaffordableSkills") != 0
                                or s.get("AIGemResourceUnsupportedCosts") != 0):
            raise BridgeError("Reservation activation evidence mismatch.")
        if reservation == 1:
            for pool in ("Life", "Mana"):
                total, free, reserved = s.get(pool), s.get(pool + "Unreserved"), s.get(pool + "Reserved")
                if not all(finite_number(v) for v in (total, free, reserved)) or min(total, free, reserved) < 0:
                    raise BridgeError("Invalid reservation resource pools.")
                if not near(total, free + reserved) or (pool == "Life" and free <= 0):
                    raise BridgeError("Reservation resource pool mismatch.")
        coverage = flag(s, "AIReservationCoverageMet")
        if coverage == 1 and (type(count) is not int or not 1 <= count <= 24 or calculated != count):
            raise BridgeError("Reservation coverage mismatch.")
        status = aggregate([aggregate(accounts), aggregate(fits), coverage, hard, resource, 1])
        if flag(s, "AIReservationValidationStatus") != status:
            raise BridgeError("Reservation validation status mismatch.")
        known = flag(s, "AIReservationScoreKnown", (0, 1))
        score = row.get("score")
        if (known and (not near(score, s.get("AIReservationWeightedGain"))
                       or any(not finite_number(s.get(k)) or s[k] < 0 for k in weighted))
                or not known and ("score" in row or "AIReservationWeightedGain" in s)):
            raise BridgeError("Reservation score evidence mismatch.")
        if known and row["changes"]:
            if not near(s.get("AIReservationGainPerChange"), score / row["changes"]):
                raise BridgeError("Reservation gain per change mismatch.")
        elif "AIReservationGainPerChange" in s:
            raise BridgeError("Unexpected reservation gain per change.")
        for stat in deltas:
            if stat in baseline and stat in s:
                if not near(s.get("AIReservationDelta" + stat), s[stat] - baseline[stat]):
                    raise BridgeError("Reservation delta mismatch.")
            elif "AIReservationDelta" + stat in s:
                raise BridgeError("Unexpected reservation delta.")
        if key == "reference":
            if known and not near(score, 0):
                raise BridgeError("Invalid reference score.")
            for stat in weighted + ("Mana", "ManaUnreserved", "LifeUnreserved", "LifeReserved", "ManaReserved",
                                     "Str", "Dex", "Int", "FireResist", "ColdResist", "LightningResist", "ChaosResist", "ManaCost"):
                if not near(s.get(stat), baseline.get(stat)):
                    raise BridgeError("Reservation reference mismatch.")
            reference = (status, known)
        evaluated.append((key, status, known, score, hypothetical, s))
        if s.get("AIReservationRank") != len(evaluated):
            raise BridgeError("Reservation rank mismatch.")
        order = (-tier[status], -known, -(score or 0), row["changes"], key != "reference", key)
        if previous is not None and order < previous:
            raise BridgeError("Reservation ranking order mismatch.")
        previous = order
    if reference is None:
        raise BridgeError("Missing reservation reference.")
    for key, status, known, score, hypothetical, s in evaluated:
        eligible = int(key != "reference" and reference == (1, 1) and status == 1 and known == 1 and score > 1e-6)
        if (flag(s, "AIReservationScenarioEligible", (0, 1)) != eligible
                or flag(s, "AIReservationRecommendationEligible", (0, 1)) != int(eligible and not hypothetical)):
            raise BridgeError("Reservation recommendation mismatch.")
    return report


def validate_report(report, job):
    if job.get("kind") == "assessment":
        from ai_build_assessment import validate_report as validate_assessment
        return validate_assessment(report, job)
    if job.get("kind") == "progression":
        return validate_progression_report(report, job)
    if job.get("kind") == "budget":
        return validate_budget_report(report, job)
    if job.get("kind") == "reservation":
        return validate_reservation_report(report, job)
    if job.get("kind") == "gem":
        return validate_gem_report(report, job)
    if job.get("kind") == "passive":
        return validate_passive_report(report, job)
    if job.get("kind") == "combination":
        return validate_combination_report(report, job)
    if job.get("kind") == "analysis":
        allowed = {"version", "kind", "id", "league", "generatedAt", "status", "baseline", "reason", "skills", "skillCount"}
        diagnostic_job = job.get("id") in {"jug-progression-passive-20261203-03",
                                            "jug-progression-passive-20261203-04",
                                            "jug-progression-gem-20261203-01",
                                            "jug-progression-equipment-20261203-01",
                                            "jug-progression-budget-20261203-01",
                                            "jug-progression-combined-20261203-01",
                                            "jug-progression-roadmap-20261203-01"}
        if diagnostic_job and isinstance(report, dict) and report.get("status") == "error":
            allowed.add("diagnostic")
        if not isinstance(report, dict) or set(report) - allowed:
            raise BridgeError("Unexpected offline analysis result fields.")
        if type(report.get("version")) is not int or report["version"] != 1 or any(
            report.get(k) != job[k] for k in ("kind", "id", "league")
        ):
            raise BridgeError("Offline analysis result does not match request.")
        if type(report.get("generatedAt")) is not int or report["generatedAt"] <= 0:
            raise BridgeError("Invalid analysis timestamp.")
        if report.get("status") == "ok":
            baseline = report.get("baseline")
            if "reason" in report or not isinstance(baseline, dict) or not baseline or any(
                type(v) not in (int, float) or not math.isfinite(v) for v in baseline.values()
            ):
                raise BridgeError("Invalid offline analysis baseline.")
            if type(baseline.get("CharacterLevel")) is not int or not 1 <= baseline["CharacterLevel"] <= 100:
                raise BridgeError("Invalid analysed character level.")
            validate_skill_resources(report)
        elif report.get("status") == "error":
            if any(key in report for key in ("baseline", "skills", "skillCount")) or report.get("reason") != "offline calculation unavailable":
                raise BridgeError("Unexpected offline analysis error.")
            if "diagnostic" in report:
                # Exact bounded schema, only for the explicit failed test job.
                # No performance, character data, free text or arbitrary fields.
                bounds = {"stage": 50, "reason": 99, "errorLine": 100000,
                          "categories": 7, "category": 7}
                d = report["diagnostic"]
                if (not diagnostic_job or not isinstance(d, dict) or set(d) != set(bounds)
                        or any(type(d[k]) is not int or not 0 <= d[k] <= limit
                               for k, limit in bounds.items())):
                    raise BridgeError("Invalid offline progression diagnostic.")
        else:
            raise BridgeError("Offline analysis has not completed.")
        return report
    if not isinstance(report, dict) or report.get("id") != job["id"] or report.get("version") != 1:
        raise BridgeError("Result does not match the current request.")
    if any(report.get(k) != job[v] for k, v in (("slot", "slot"), ("league", "league"), ("maxChaos", "maxChaos"))):
        raise BridgeError("Result slot, league or budget mismatch.")
    if report.get("status") not in {"ok", "error"}:
        raise BridgeError("Result has not completed.")
    # Explicit output schema: never send settings, tokens, seller fields or raw API payloads.
    allowed = {"version", "id", "slot", "league", "realm", "maxChaos", "candidates",
               "generatedAt", "status", "reason", "baseline", "searchUrl"}
    if set(report) - allowed:
        raise BridgeError("Unrecognized result fields; refusing upload.")
    rows = report.get("candidates")
    if not isinstance(rows, list) or len(rows) > 100:
        raise BridgeError("Invalid candidate list.")
    for row in rows:
        if not isinstance(row, dict) or set(row) - {"itemText", "amount", "currency", "stats", "score"}:
            raise BridgeError("Unexpected candidate fields; refusing upload.")
        if row.get("currency") != "chaos" or type(row.get("amount")) not in (int, float) or not 0 < row["amount"] <= job["maxChaos"]:
            raise BridgeError("Candidate price outside requested budget.")
        if not isinstance(row.get("itemText"), str) or len(row["itemText"]) > 32768:
            raise BridgeError("Invalid item text.")
        if not isinstance(row.get("stats"), dict) or any(type(v) not in (int, float) for v in row["stats"].values()):
            raise BridgeError("Invalid candidate stats.")
    baseline = report.get("baseline", {})
    if not isinstance(baseline, dict) or any(type(v) not in (int, float) for v in baseline.values()):
        raise BridgeError("Invalid baseline.")
    url = report.get("searchUrl")
    if url is not None and (not isinstance(url, str) or not url.startswith("https://www.pathofexile.com/trade/search/")):
        raise BridgeError("Unexpected search URL.")
    return report

def cycle(root, args):
    branch = verify_private()
    job = read_remote("request.json", branch, MAX_REQUEST)
    if (root / "workflow-active.json").exists() or (isinstance(job, dict) and job.get("kind") == "workflow"):
        from ai_build_workflow import protect_active, workflow_cycle
        protect_active(root, job, branch)
        if isinstance(job, dict) and job.get("kind") == "workflow":
            return workflow_cycle(root, args, branch, job)
    if isinstance(job, dict) and isinstance(job.get("id"), str) and job["id"].startswith("wf-"):
        raise BridgeError("Workflow child IDs are reserved for local execution.")
    if job is None:
        return "No request in private mailbox."
    if isinstance(job, dict) and job.get("kind") == "trade_search":
        from ai_trade_transport import trade_cycle
        return trade_cycle(root, args, branch, job)
    job = validate_request(job, args.league, args.level, args.max_chaos)
    analysis = job.get("kind") in {"analysis", "combination", "passive", "gem", "reservation", "budget", "progression", "assessment"}
    filename = "result-" + job["id"] + ".json"
    remote_path = "results/" + filename
    if read_remote(remote_path, branch, MAX_REPORT) is not None:
        return "Request " + job["id"] + " already returned."
    if analysis and not (root / "auto-analysis.enabled").is_file():
        return "Offline analysis paused. Local opt-in marker is missing."
    local_report = root / filename
    if local_report.exists():
        report = validate_report(read_local(local_report, MAX_REPORT), job)
        if job.get("kind") == "analysis":
            summary = summarize(report)
            if summary is not None:
                report["resourceSummary"] = summary
        if job.get("kind") == "assessment" and report.get("status") == "ok":
            from ai_build_orchestration import build_plan
            report["orchestration"] = build_plan(report, args.league, args.level, args.max_chaos)
        # Recheck privacy before publishing; remote results are immutable per ID.
        if verify_private() != branch:
            raise BridgeError("Mailbox default branch changed.")
        encoded = json.dumps(report, indent=2, allow_nan=False).encode("utf-8")
        if len(encoded) > MAX_REPORT:
            raise BridgeError("Report too large.")
        api("repos/" + REPO + "/contents/" + remote_path, "PUT", {
            "message": "Return PoB analysis result " + job["id"] if analysis else "Return PoB trade result " + job["id"],
            "content": base64.b64encode(encoded).decode("ascii"),
            "branch": branch,
        })
        return "Returned result " + job["id"] + " to private GitHub mailbox."
    request_path = root / "request.json"
    if request_path.exists():
        current = read_local(request_path, MAX_REQUEST)
        current_id = current.get("id") if isinstance(current, dict) else None
        if not isinstance(current_id, str) or not ID.fullmatch(current_id):
            raise BridgeError("Existing local request is invalid; inspect it manually.")
        if current_id == job["id"]:
            if current != job:
                raise BridgeError("Remote request changed without a new ID.")
            return "Offline analysis ready. PoB will process it automatically." if analysis else "Request ready. Click AI Search (local) once in PoB."
        if not (root / ("result-" + current_id + ".json")).exists():
            return "A different local request is still outstanding; complete it first."
    atomic_write(request_path, job)
    return "New offline analysis staged. No click required." if analysis else "New request staged. Review it and click AI Search (local) once in PoB."

def acquire_mailbox_lock(root):
    """Hold the first byte of a persistent lock file until the session exits."""
    stream = (root / "mailbox.lock").open("a+b")
    try:
        if os.name == "nt":
            import msvcrt
            if stream.tell() == 0:
                stream.write(b"\0")
                stream.flush()
            stream.seek(0)
            try:
                msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
            except OSError:
                raise BridgeError("A mailbox session is already running.") from None
        else:
            import fcntl
            try:
                fcntl.flock(stream.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                raise BridgeError("A mailbox session is already running.") from None
        return stream
    except BaseException:
        stream.close()
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--league", required=True)
    parser.add_argument("--level", required=True, type=int, choices=range(1, 101), metavar="1-100")
    parser.add_argument("--max-chaos", required=True, type=int, metavar="N")
    parser.add_argument("--watch", action="store_true", help="Poll private mailbox every 30 seconds until Ctrl+C.")
    args = parser.parse_args()
    if not 1 <= args.max_chaos <= 10000:
        parser.error("max-chaos must be between 1 and 10000")
    local = os.environ.get("LOCALAPPDATA")
    if not local:
        parser.error("LOCALAPPDATA unavailable; use Windows.")
    root = Path(local) / "PoBTradeBridge"
    root.mkdir(parents=True, exist_ok=True)
    try:
        lock = acquire_mailbox_lock(root)
    except (BridgeError, OSError) as exc:
        print("Mailbox stopped: " + str(exc), flush=True)
        return 1
    previous = None
    try:
        while True:
            try:
                message = cycle(root, args)
            except (BridgeError, OSError, ValueError) as exc:
                message = "Mailbox stopped: " + str(exc)
                print(message, flush=True)
                return 1
            if message != previous:
                print(message, flush=True)
                previous = message
            if not args.watch:
                return 0
            time.sleep(30)
    except KeyboardInterrupt:
        print("Mailbox stopped.")
        return 0
    finally:
        lock.close()

if __name__ == "__main__":
    raise SystemExit(main())
