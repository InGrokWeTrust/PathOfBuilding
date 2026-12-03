"""Offline validation of user-observed listings, never proof of live availability.

The caller must obtain local consent and supply a trusted observation window.
Native PoB remains responsible for item parsing, requirements and compatibility.
"""
import hashlib
import re
from decimal import Decimal
from urllib.parse import quote

from ai_trade_mailbox import BridgeError, CHAOS_SCALE, chaos_units
from ai_trade_search import validate_trade_search_plan

MAX_ITEM_BYTES = 4096
MAX_OBSERVATION_AGE = 300
ROW_FIELDS = frozenset({
    "source", "realm", "league", "slot", "searchUrl", "listingId",
    "observedAt", "currency", "amount", "itemText",
})
QUERY_ID = re.compile(r"[A-Za-z0-9_-]{1,64}")
LISTING_ID = re.compile(r"[A-Za-z0-9_-]{1,128}")
PRICE_NOTE = re.compile(r"Note: ~(?:b/o|price) ([0-9]{1,5}(?:\.[0-9]{1,6})?) chaos")


def _item_evidence(raw, units):
    if (not isinstance(raw, str) or not raw.strip()
            or any(ord(c) < 32 and c not in "\r\n\t" or ord(c) == 127 for c in raw)):
        raise BridgeError("Invalid manual item text.")
    try:
        if len(raw.encode("utf-8")) > MAX_ITEM_BYTES:
            raise BridgeError("Manual item text exceeds size limit.")
    except UnicodeError:
        raise BridgeError("Invalid manual item text encoding.") from None
    lines = [line.rstrip() for line in raw.replace("\r\n", "\n").replace("\r", "\n").split("\n")]
    lines = "\n".join(lines).strip().split("\n")
    rarity_index = 1 if lines[0].startswith("Item Class: ") else 0
    if (len(lines) < rarity_index + 3
            or lines[rarity_index] not in {"Rarity: Normal", "Rarity: Magic", "Rarity: Rare", "Rarity: Unique"}
            or any(line.strip().lower() in {"corrupted", "mirrored", "unidentified"} for line in lines)):
        raise BridgeError("Unsupported or incomplete manual item evidence.")
    notes = [line.strip() for line in lines if line.strip().startswith("Note:")]
    if notes:
        match = PRICE_NOTE.fullmatch(notes[0])
        if len(notes) != 1 or match is None or Decimal(match.group(1)) * CHAOS_SCALE != units:
            raise BridgeError("Copied price note is unsupported or conflicts with observed price.")
    # Do not pass listing notes to the native calculator or count a changed price
    # as a different item. No inference about legal modifiers is made here.
    item_text = "\n".join(line for line in lines if not line.strip().startswith("Note:")).strip()
    item_key = hashlib.sha256(item_text.encode("utf-8")).hexdigest()
    return item_text, item_key


def validate_manual_listing_batch(plan, rows, *, issued_at, now):
    """Return detached normalized evidence, or reject the entire batch.

    These are self-reported observations. A query reference or listing ID is
    not independently verified. A missing listing ID is represented by None,
    never an invented market identity. Native evaluation and a separate
    availability check are still required for any actionable recommendation.
    """
    if not isinstance(plan, dict):
        raise BridgeError("Invalid manual listing plan.")
    validate_trade_search_plan(plan, plan.get("league"), plan.get("expectedLevel"),
                               plan.get("maxChaos"))
    if (type(issued_at) is not int or type(now) is not int
            or issued_at <= 0 or not issued_at <= now < issued_at + MAX_OBSERVATION_AGE):
        raise BridgeError("Invalid or expired manual observation window.")
    if type(rows) is not list or len(rows) > plan["maxCandidates"]:
        raise BridgeError("Manual listing count exceeds approved scope.")
    prefix = "https://www.pathofexile.com/trade/search/" + quote(plan["league"], safe="") + "/"
    seen_items, seen_listings = set(), set()
    result = []
    for row in rows:
        if type(row) is not dict or set(row) != ROW_FIELDS:
            raise BridgeError("Invalid manual listing fields.")
        if any(row[key] != plan[key] for key in ("source", "realm", "league", "slot", "currency")):
            raise BridgeError("Manual listing scope mismatch.")
        url = row["searchUrl"]
        if (not isinstance(url, str) or not url.startswith(prefix)
                or not QUERY_ID.fullmatch(url[len(prefix):])):
            raise BridgeError("Invalid official trade search reference.")
        listing_id = row["listingId"]
        if listing_id is not None and (not isinstance(listing_id, str)
                                      or not LISTING_ID.fullmatch(listing_id)):
            raise BridgeError("Invalid reported listing identity.")
        observed = row["observedAt"]
        if (type(observed) is not int or not issued_at <= observed <= now
                or now - observed >= MAX_OBSERVATION_AGE):
            raise BridgeError("Stale or future manual listing observation.")
        units = chaos_units(row["amount"])
        if not 0 < units <= plan["maxChaos"] * CHAOS_SCALE:
            raise BridgeError("Manual listing price outside approved budget.")
        item_text, item_key = _item_evidence(row["itemText"], units)
        if item_key in seen_items or (listing_id is not None and listing_id in seen_listings):
            raise BridgeError("Duplicate manual listing or indistinguishable item evidence.")
        seen_items.add(item_key)
        if listing_id is not None:
            seen_listings.add(listing_id)
        result.append({
            "id": "manual-" + item_key, "source": "manual", "realm": row["realm"],
            "league": row["league"], "slot": row["slot"], "searchUrl": url,
            "listingId": listing_id, "observedAt": observed,
            "currency": "chaos", "amount": units / CHAOS_SCALE,
            "priceUnits": units, "itemText": item_text,
            "manualObserved": 1, "marketConfirmed": 0, "recommendationEligible": 0,
        })
    return result
