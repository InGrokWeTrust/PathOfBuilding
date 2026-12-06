"""Local-only, disposable reference calculation probe; not a mailbox request.

Uses the checkout's committed Windows LuaJIT DLL in a separate Python process.
Never writes to the source checkout, reference file, or real PoB user directory.
This is not an OS security sandbox and must only run trusted PoB source.
"""
import argparse
import ctypes
import hashlib
import json
import math
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import zlib

MAX_XML = 8 * 1024 * 1024
MAX_ARCHIVE = 2 * 1024 * 1024 * 1024
MAX_REPORT = 512 * 1024
MAX_COMPRESSED = 64 * 1024 * 1024
MAX_INFLATED = 512 * 1024 * 1024
MAX_JEWEL_TOTAL = 2 * 1024 * 1024 * 1024
JEWEL_NAMES = ("GloriousVanity", "LethalPride", "BrutalRestraint", "MilitantFaith",
               "ElegantHubris", "HeroicTragedy", "AbyssTecrod", "AbyssUlaman",
               "AbyssKurgal", "AbyssAmanamu", "AbyssZorath")
WORKER_STAGES = {"starting", "dll", "lua", "close", "report"}
METRICS = frozenset("""CombinedDPS TotalEHP PhysicalMaximumHitTaken ChaosMaximumHitTaken
Life LifeUnreserved Mana ManaUnreserved AIAssessmentPreservation AIAssessmentReferenceMet
AIResourceSkillCount AIResourceCalculatedCount AttributeRequirementsMet MainSkillManaAffordable
AIGemRequirementsMet AIGemSocketsMet AIGemSupportsMet AIGemActiveSkillsMet AIGemTriggersMet
AIGemMainSkillMet AIGemItemsMet AIGemResourceActivationMet AIGemResourceReservationMet
AIGemResourceStatus AIProgressionPointCeilingMet""".split())
PHASES = {"bootstrap", "engine_init", "input", "load", "assessment",
          "load_prompt", "load_mode", "load_transition", "load_popup",
          "assessment_no_baseline", "assessment_missing_metrics", "assessment_nonpositive",
          "assessment_preservation", "assessment_zero_dps", "assessment_native_mismatch",
          "assessment_native_exception"}


class ProbeError(Exception):
    pass


def inflate_bytes(data, limit=MAX_INFLATED):
    """Match PoB Inflate's zlib/gzip contract; reject incomplete or excess data."""
    if not isinstance(data, bytes) or not 0 < len(data) <= MAX_COMPRESSED:
        raise ProbeError("compressed_size")
    try:
        decoder = zlib.decompressobj(zlib.MAX_WBITS | 32)
        output = decoder.decompress(data, limit + 1)
        if len(output) > limit or decoder.unconsumed_tail:
            raise ProbeError("inflated_size")
        if not decoder.eof or decoder.unused_data:
            raise ProbeError("compressed_stream")
        return output
    except zlib.error:
        raise ProbeError("compressed_stream") from None


def inflate_files(parts, target, limit=MAX_INFLATED):
    """Stream an exact single zlib/gzip member, including numbered file parts."""
    compressed = 0
    written = 0
    decoder = zlib.decompressobj(zlib.MAX_WBITS | 32)
    try:
        with target.open("xb") as out:
            for part in parts:
                with part.open("rb") as inp:
                    while True:
                        chunk = inp.read(65536)
                        if not chunk:
                            break
                        compressed += len(chunk)
                        if compressed > MAX_COMPRESSED or decoder.eof:
                            raise ProbeError("jewel_data")
                        while chunk:
                            data = decoder.decompress(chunk, min(1024 * 1024, limit - written + 1))
                            written += len(data)
                            if written > limit or decoder.unused_data:
                                raise ProbeError("jewel_data")
                            out.write(data)
                            chunk = decoder.unconsumed_tail
            if not decoder.eof or not written:
                raise ProbeError("jewel_data")
    except zlib.error:
        raise ProbeError("jewel_data") from None
    return written


def prepare_jewel_tables(scratch):
    source = scratch / "src" / "Data" / "TimelessJewelData"
    target = scratch / "private" / "jewel-data"
    target.mkdir()
    total = 0
    for name in JEWEL_NAMES:
        single = source / (name + ".zip")
        parts = list(source.glob(name + ".zip.part*"))
        if single.is_file() and not parts:
            parts = [single]
        elif not single.exists() and parts and len(parts) <= 32:
            expected = [source / (name + ".zip.part" + str(i)) for i in range(len(parts))]
            if set(parts) != set(expected) or not all(p.is_file() for p in expected):
                raise ProbeError("jewel_data")
            parts = expected
        else:
            raise ProbeError("jewel_data")
        free = shutil.disk_usage(scratch).free
        limit = min(MAX_INFLATED, MAX_JEWEL_TOTAL - total, free - 256 * 1024 * 1024)
        if limit <= 0:
            raise ProbeError("scratch_space")
        total += inflate_files(parts, target / (name + ".bin"), limit)


def worker_exit_code(scratch, returncode):
    try:
        with (scratch / "worker-stage.txt").open("r", encoding="ascii") as f:
            stage = f.read(32)
    except (OSError, UnicodeError):
        stage = "starting"
    if stage not in WORKER_STAGES:
        stage = "starting"
    return "worker_exit_" + stage + "_" + format(returncode & 0xffffffff, "08x")


def read_xml(path):
    with path.open("rb") as handle:
        data = handle.read(MAX_XML + 1)
    if not data or len(data) > MAX_XML or b"<!DOCTYPE" in data.upper() or b"<!ENTITY" in data.upper():
        raise ProbeError("reference_input")
    return data


def validate_context(value):
    if not isinstance(value, dict) or type(value.get("version")) is not int or value["version"] != 1:
        raise ProbeError("report_schema")
    if value.get("status") == "unavailable" and set(value) == {"version", "status"}:
        return value
    fields = {"version", "status", "assumptions", "skill", "part", "enemyLevel",
              "enemyBoss", "flasks", "power", "frenzy", "endurance", "rage"}
    if set(value) != fields or value.get("status") != "captured":
        raise ProbeError("report_schema")
    for key, limit in (("assumptions", 65536), ("skill", 160), ("enemyBoss", 160)):
        v = value[key]
        if not isinstance(v, str) or not 0 < len(v.encode("utf-8")) <= limit:
            raise ProbeError("report_schema")
        if key != "assumptions" and any(ord(c) < 32 or ord(c) == 127 for c in v):
            raise ProbeError("report_schema")
    for key, lo, hi in (("part", 1, 1000), ("enemyLevel", 1, 100), ("flasks", 0, 5)):
        if type(value[key]) is not int or not lo <= value[key] <= hi:
            raise ProbeError("report_schema")
    for key in ("power", "frenzy", "endurance", "rage"):
        v = value[key]
        if type(v) not in (int, float) or not math.isfinite(v) or not 0 <= v <= 1000000:
            raise ProbeError("report_schema")
    return value


RESOURCE_DIAGNOSTICS = frozenset(["ManaCost","ManaCostPayablePool","ManaUnreserved","ManaPerSecondCost","LifeCost","LifeUnreserved","ESCost","RageCost","SoulCost","AIManaFullPoolBurstMargin","AIManaAllRatesCombatMargin","AIRecoveryLifeAllRatesCombatMargin","AIGemResourceLifeBurstMargin","AIGemResourceUnsupportedCosts","AIGemResourceUnaffordableSkills","AIResourceManaComplete","AIResourceLifeComplete"])


# Only fixed slot identifiers and bounded numeric evidence may cross the local receipt.
RESOURCE_DIAGNOSTICS = RESOURCE_DIAGNOSTICS | frozenset([
    "AIManaOneUseEach", "AIManaSumNativeRates", "AILifeOneUseEach", "AILifeSumNativeRates",
    "AIReferenceConfiguredResourceStatus", "AIReferenceResourceFixturePassed", "AIReferenceSocketFixturePassed",
    "AIReferenceSocketUnassigned", "AIReferenceSocketOtherSlots", "AIReferenceRequiredManaCost",
    "AIReferenceRequiredManaRate", "AIReferenceEligibleManaCost", "AIReferenceEligibleManaRate",
]) | frozenset("AIRefSocket" + slot + field
    for slot in ("Weapon1", "Weapon2", "BodyArmour", "Helmet", "Gloves", "Boots", "Ring1", "Ring2", "Ring3", "Amulet", "Belt")
    for field in ("Status", "Capacity", "Links", "Colours", "NeedR", "NeedG", "NeedB", "NeedW",
                  "HaveR", "HaveG", "HaveB", "HaveW", "From", "To"))


def validate_resources(value):
    if not isinstance(value, dict) or not set(value).issubset(RESOURCE_DIAGNOSTICS):
        raise ProbeError("report_schema")
    if any(type(v) not in (int, float) or not math.isfinite(v) or abs(v) > 1e15 for v in value.values()):
        raise ProbeError("report_schema")
    return value


def validate_mechanics(value, metrics):
    """Bounded local native resource rows; not a mailbox field or rotation proof."""
    required = {"skill", "main", "activation", "manaReason", "unsupported",
                "manaException", "sourceSlot", "triggered"}
    optional = {"ManaCost", "ManaCostPayablePool", "ManaPerSecondCost",
                "LifeCost", "LifeUnreserved", "LifePerSecondCost"}
    def enum(v, allowed):
        return type(v) is int and v in allowed
    if (not isinstance(value, dict)
            or set(value) != {"version", "complete", "rows", "fixturePassed", "fixtureTotal"}
            or not enum(value["version"], (1,)) or not enum(value["complete"], (0, 1))
            or not enum(value["fixturePassed"], (45,)) or not enum(value["fixtureTotal"], (45,))
            or not isinstance(value["rows"], list) or len(value["rows"]) > 24):
        raise ProbeError("report_schema")
    main, status = 0, 1
    for row in value["rows"]:
        if (not isinstance(row, dict) or not required.issubset(row) or not set(row).issubset(required | optional)
                or not isinstance(row["skill"], str) or not 1 <= len(row["skill"].encode("utf-8", "replace")) <= 160
                or any(ord(c) < 32 or ord(c) == 127 for c in row["skill"])
                or any(not enum(row[k], (0, 1)) for k in ("main", "triggered", "unsupported"))
                or any(not enum(row[k], (-1, 0, 1)) for k in ("activation", "manaException"))
                or not enum(row["manaReason"], (-1, 0, 1, 2))
                or not enum(row["sourceSlot"], (1, 2) if row["manaException"] == 1 else (0,))
                or any(type(row[k]) not in (int, float) or not math.isfinite(row[k])
                       or not 0 <= row[k] < 1e12 for k in set(row) & optional)):
            raise ProbeError("report_schema")
        reason = row["manaReason"]
        cost, pool = row.get("ManaCost"), row.get("ManaCostPayablePool")
        if reason != -1:
            if cost is None or pool is None:
                raise ProbeError("report_schema")
            if ((reason == 1 and cost > pool) or (reason in (0, 2) and cost <= pool)
                    or (reason == 2 and row["manaException"] != 1)
                    or (reason == 0 and row["manaException"] != 0)):
                raise ProbeError("report_schema")
        life, free_life = row.get("LifeCost"), row.get("LifeUnreserved")
        if row["activation"] == 1 and (row["unsupported"] or reason not in (1, 2)
                or life is None or free_life is None or (life > 0 and life >= free_life)):
            raise ProbeError("report_schema")
        if row["activation"] == 0:
            status = 0
        elif row["activation"] == -1 and status != 0:
            status = -1
        if row["main"] == 1:
            main += 1
            if value["complete"] == 1 and reason == 2 and metrics["MainSkillManaAffordable"] != 1:
                raise ProbeError("report_schema")
    if value["complete"] == 1:
        count = len(value["rows"])
        if (count < 1 or count != metrics["AIResourceSkillCount"] or count != metrics["AIResourceCalculatedCount"]
                or main != 1 or status != metrics["AIGemResourceActivationMet"]):
            raise ProbeError("report_schema")
    elif metrics["AIGemResourceActivationMet"] == 1 or metrics["AIGemResourceStatus"] == 1:
        raise ProbeError("report_schema")
    return value


def validate_conditions(value, graph, tree, context):
    """Configured native observations, never a sustain or contribution claim."""
    def require(ok):
        if not ok:
            raise ProbeError("report_schema")
    def fields(v, names):
        return isinstance(v, dict) and set(v) == set(names.split())
    def integer(v, lo, hi):
        return type(v) is int and lo <= v <= hi
    def num(v):
        return type(v) in (int, float) and -1e12 < v < 1e12
    def array(v, cap):
        return isinstance(v, list) and len(v) <= cap
    require(isinstance(value, dict) and integer(value.get("version"), 1, 1))
    if value.get("status") == "unavailable":
        require(fields(value, "version status reason") and value["reason"] in
                ("fixture", "context", "capture", "validation", "not_captured"))
        return
    caps = {"auras": 24, "reservation": 48, "pools": 2, "flasks": 5, "conditions": 18, "stats": 14, "relationships": 512}
    require((fields(value, "version status uptime fixturePassed fixtureTotal auras reservation pools flasks conditions stats relationships issues")
             or fields(value, "version status uptime fixturePassed fixtureTotal auras reservation pools flasks conditions stats relationships issues sourceLinks"))
            and value["status"] == "partial" and value["uptime"] == "unverified"
            and integer(value["fixturePassed"], 25, 25) and integer(value["fixtureTotal"], 25, 25)
            and all(array(value[k], cap) for k, cap in caps.items()) and array(value["issues"], 5))
    sections = ("auras", "reservation", "flasks", "conditions", "relationships")
    require(all(isinstance(k, str) and k in sections and not value[k] for k in value["issues"])
            and len(set(value["issues"])) == len(value["issues"]))
    failed = set(value["issues"])
    require(len(value["pools"]) == (0 if "reservation" in failed else 2)
            and ("conditions" not in failed or not value["stats"])
            and len(value["conditions"]) == (0 if "conditions" in failed else 18)
            and ("flasks" in failed or len(value["flasks"]) == context["flasks"]))
    seen = set()
    for e in value["auras"]:
        require(fields(e, "skill disabled selfMerged effect disableFlag enableFlag")
                and integer(e["skill"], 1, len(graph["skills"])) and e["skill"] not in seen
                and all(integer(e[k], 0, 1) for k in ("disabled", "selfMerged", "disableFlag", "enableFlag"))
                and num(e["effect"]) and e["effect"] >= 0 and (e["selfMerged"] or e["effect"] == 0)
                and not (e["disabled"] and e["selfMerged"])
                and bool(e["disabled"]) == (graph["skills"][e["skill"] - 1]["state"] == "disabled"))
        seen.add(e["skill"])
    seen = set()
    for e in value["reservation"]:
        require(fields(e, "skill pool baseFlat basePercent reservedFlat reservedPercent efficiency efficiencyMore supportMultiplier")
                and integer(e["skill"], 1, len(graph["skills"])) and e["pool"] in ("Mana", "Life")
                and all(num(e[k]) for k in ("baseFlat", "basePercent", "reservedFlat", "reservedPercent", "efficiency", "efficiencyMore", "supportMultiplier")))
        key = (e["skill"], e["pool"])
        require(key not in seen)
        seen.add(key)
    require(all(((i, "Mana") in seen) == ((i, "Life") in seen) for i in range(1, len(graph["skills"]) + 1)))
    seen = set()
    for e in value["pools"]:
        require(fields(e, "pool max raw reserved unreserved") and e["pool"] in ("Mana", "Life") and e["pool"] not in seen
                and all(num(e[k]) for k in ("max", "raw", "reserved", "unreserved")) and e["max"] >= 0
                and (e["max"] == 0 or (e["reserved"] == min(e["raw"], e["max"]) and e["unreserved"] == e["max"] - e["raw"])))
        seen.add(e["pool"])
    seen = set()
    for e in value["flasks"]:
        require(fields(e, "slot itemId evaluated factor duration chargesMax chargesUsed") and integer(e["slot"], 1, 5)
                and e["slot"] not in seen and integer(e["itemId"], 1, 1000000) and integer(e["evaluated"], 0, 1)
                and num(e["factor"]) and (e["evaluated"] or e["factor"] == 0)
                and all(num(e[k]) and e[k] >= 0 for k in ("duration", "chargesMax", "chargesUsed")))
        seen.add(e["slot"])
    player = ("Onslaught", "Fortified", "OnConsecratedGround", "Stationary", "Moving", "HaveTailwind", "Elusive", "ArcaneSurge",
              "AffectedByPurityofFire", "AffectedByArcticArmour", "HaveMaximumRage")
    enemy = ("Shocked", "Withered", "OnConsecratedGround", "Chilled", "Ignited", "Intimidated", "Unnerved")
    allowed = {("player", k) for k in player} | {("enemy", k) for k in enemy}
    seen = set()
    for e in value["conditions"]:
        require(fields(e, "actor kind active") and isinstance(e["actor"], str) and isinstance(e["kind"], str)
                and integer(e["active"], 0, 1))
        key = (e["actor"], e["kind"])
        require(key in allowed and key not in seen)
        seen.add(key)
    stats = ("PowerCharges", "FrenzyCharges", "EnduranceCharges", "Rage", "MaximumRage", "PowerChargesMin", "FrenzyChargesMin",
             "EnduranceChargesMin", "PowerChargesMax", "FrenzyChargesMax", "EnduranceChargesMax", "FortificationStacks", "MaximumFortification", "CurrentShock")
    seen = {}
    for e in value["stats"]:
        require(fields(e, "kind value") and isinstance(e["kind"], str) and e["kind"] in stats and e["kind"] not in seen and num(e["value"]))
        seen[e["kind"]] = e["value"]
    if "conditions" not in failed:
        require(all(seen.get(k, 0) == context[c] for k, c in
                    (("PowerCharges", "power"), ("FrenzyCharges", "frenzy"), ("EnduranceCharges", "endurance"), ("Rage", "rage"))))
    nodes = {n["id"]: n for n in tree.get("nodes", [])}
    jewels = {j["socket"]: j for j in tree.get("jewels", [])}
    seen = set()
    for e in value["relationships"]:
        require(fields(e, "kind node socket partner") and integer(e["node"], 1, 1000000000)
                and integer(e["socket"], 1, 1000000000) and integer(e["partner"], 0, 1000000000)
                and e["node"] in nodes and e["socket"] in jewels)
        n, j = nodes[e["node"]], jewels[e["socket"]]
        require((e["kind"] == "cluster_parent" and n["clusterSocket"] == e["socket"] and j["kind"] == "cluster" and e["partner"] == 0)
                or (e["kind"] == "conquest_identity" and n["conquered"] == 1 and j["kind"] == "timeless_or_abyss_conquest" and e["partner"] == 0)
                or (e["kind"] == "forbidden_pair" and n["granted"] == 1 and n["ascendancy"] != "none"
                    and e["partner"] in jewels and e["partner"] != e["socket"] and j["kind"] == "unique" and jewels[e["partner"]]["kind"] == "unique"))
        key = (e["kind"], e["node"])
        require(key not in seen)
        seen.add(key)
    if "sourceLinks" in value:
        links = value["sourceLinks"]
        require(array(links, 128))
        paired = {e["node"] for e in value["relationships"] if e["kind"] == "forbidden_pair"}
        expected = {("grant", n["id"], "") for n in nodes.values() if n["granted"] == 1 and n["id"] not in paired}
        expected.update(("aura", e["skill"], flag) for e in value["auras"]
                        for field, flag in (("disableFlag", "DisableSkill"), ("enableFlag", "EnableSkill")) if e[field] == 1)
        items = {e["slot"]: e["itemId"] for e in graph["items"]}
        seen = set()
        total = 0
        for row in links:
            require(fields(row, "kind target flag sources unmatched") and row["kind"] in ("grant", "aura")
                    and integer(row["target"], 1, 1000000000) and isinstance(row["flag"], str)
                    and array(row["sources"], 64) and integer(row["unmatched"], 0, 256)
                    and (row["sources"] or row["unmatched"] > 0))
            total += len(row["sources"])
            require(total <= 512)
            key = (row["kind"], row["target"], row["flag"])
            require(key in expected and key not in seen)
            seen.add(key)
            unique = set()
            for e in row["sources"]:
                require(fields(e, "kind id slot") and integer(e["id"], 1, 1000000000) and isinstance(e["slot"], str))
                require((e["kind"] == "equipment" and items.get(e["slot"]) == e["id"])
                        or (e["kind"] == "tree" and not e["slot"] and e["id"] in nodes
                            and not (row["kind"] == "grant" and e["id"] == row["target"]))
                        or (e["kind"] == "jewel" and not e["slot"] and e["id"] in jewels))
                k = (e["kind"], e["id"], e["slot"])
                require(k not in unique)
                unique.add(k)
        require(seen == expected)


def validate_tree_defence(value, graph):
    """Strict bounded inventory, not causal contribution or a viability gate."""
    def require(ok):
        if not ok:
            raise ProbeError("report_schema")
    def fields(v, names):
        return isinstance(v, dict) and set(v) == set(names.split())
    def integer(v, lo, hi):
        return type(v) is int and lo <= v <= hi
    def num(v):
        return type(v) in (int, float) and -1e12 < v < 1e12
    def array(v, cap):
        return isinstance(v, list) and len(v) <= cap
    require(isinstance(value, dict) and integer(value.get("version"), 1, 1))
    if value.get("status") == "unavailable":
        require(fields(value, "version status reason") and value["reason"] in
                ("fixture", "capture", "context", "validation", "not_captured"))
        return
    require(fields(value, "version status uptime fixturePassed fixtureTotal nodes jewels defence shifts modifiers issues")
            and value["status"] == "partial" and value["uptime"] == "unverified"
            and integer(value["fixturePassed"], 24, 24) and integer(value["fixtureTotal"], 24, 24))
    caps = {"nodes": 512, "jewels": 64, "defence": 18, "shifts": 50, "modifiers": 512}
    require(all(array(value[k], cap) for k, cap in caps.items()) and array(value["issues"], 5)
            and all(isinstance(k, str) and k in caps and not value[k] for k in value["issues"])
            and len(set(value["issues"])) == len(value["issues"]))
    failed = set(value["issues"])
    require(("nodes" in failed or value["nodes"]) and ("defence" in failed or value["defence"])
            and ("shifts" in failed or len(value["shifts"]) == 50))
    nodes, jewels = set(), set()
    prev = 0
    for e in value["nodes"]:
        require(fields(e, "id kind ascendancy granted clusterSocket mastery tattoo runegraft conquered")
                and integer(e["id"], prev + 1, 1000000000)
                and e["kind"] in ("ClassStart", "AscendClassStart", "Normal", "Notable", "Keystone", "Mastery", "Socket", "unknown")
                and e["ascendancy"] in ("none", "primary", "bloodline")
                and all(integer(e[k], 0, 1) for k in ("granted", "tattoo", "runegraft", "conquered"))
                and integer(e["clusterSocket"], 0, 1000000000) and integer(e["mastery"], 0, 1000000000)
                and e["tattoo"] + e["runegraft"] <= 1
                and (not e["mastery"] or (e["kind"] == "Mastery" and not e["runegraft"])))
        nodes.add(e["id"])
        prev = e["id"]
    prev = 0
    for e in value["jewels"]:
        require(fields(e, "socket itemId kind") and integer(e["socket"], prev + 1, 1000000000)
                and integer(e["itemId"], 1, 1000000) and ("nodes" in failed or e["socket"] in nodes)
                and e["kind"] in ("ordinary", "cluster", "unique", "timeless_or_abyss_conquest"))
        jewels.add(e["socket"])
        prev = e["socket"]
    totals = ("Armour", "Evasion", "Ward", "BlockChance", "BlockChanceMax", "SpellBlockChance", "SpellBlockChanceMax",
              "SpellSuppressionChance", "SpellSuppressionEffect", "DamageReductionMax", "FireResist", "ColdResist",
              "LightningResist", "ChaosResist", "Life", "EnergyShield", "PhysicalMaximumHitTaken", "ChaosMaximumHitTaken")
    seen = set()
    for e in value["defence"]:
        require(fields(e, "kind value") and isinstance(e["kind"], str) and e["kind"] in totals
                and e["kind"] not in seen and num(e["value"]))
        seen.add(e["kind"])
    types = ("Physical", "Fire", "Cold", "Lightning", "Chaos")
    seen = set()
    for e in value["shifts"]:
        require(fields(e, "mode from to value") and e["mode"] in ("hit", "dot")
                and e["from"] in types and e["to"] in types and num(e["value"]) and e["value"] >= 0)
        key = (e["mode"], e["from"], e["to"])
        require(key not in seen)
        seen.add(key)
    names = ("BlockChance", "BlockChanceMax", "SpellBlockChance", "SpellBlockChanceMax", "SpellSuppressionChance",
             "SpellSuppressionEffect", "PhysicalDamageReduction", "DamageReductionMax", "FireResist", "ColdResist", "LightningResist",
             "ChaosResist", "FireResistMax", "ColdResistMax", "LightningResistMax", "ChaosResistMax", "ElementalResistMax",
             "Life", "EnergyShield", "Armour", "Evasion", "Ward", "LifeRecoup", "LifeRegen", "LifeRegenPercent", "DamageTaken",
             "DamageTakenWhenHit", "ElementalDamageTaken", "ElementalDamageTakenWhenHit")
    queries = {(name, typ) for name in names for typ in ("BASE", "INC", "MORE")}
    tags = ("DamageTakenAs", "DamageFromHitsTakenAs", "DamageTakenOverTimeAs")
    queries.update((src + tag + dst, "BASE") for src in types for dst in types if src != dst for tag in tags)
    queries.update(("Elemental" + tag + dst, "BASE") for dst in types for tag in tags)
    queries.update(("ArmourAppliesTo" + dst + "DamageTaken", "BASE") for dst in types)
    queries.update(("ArmourDoesNotApplyTo" + dst + "DamageTaken", "FLAG") for dst in types)
    queries.update((src + tag, typ) for src in types for tag in ("DamageTaken", "DamageTakenWhenHit") for typ in ("INC", "MORE"))
    queries.update((name, "FLAG") for name in ("SpellBlockChanceIsBlockChance", "SpellBlockChanceMaxIsBlockChanceMax",
                                              "ElementalResistMaxIsHighestResistMax"))
    items = {item["slot"]: item["itemId"] for item in graph["items"]}
    for e in value["modifiers"]:
        require(fields(e, "kind type value source id slot") and isinstance(e["kind"], str) and isinstance(e["type"], str)
                and (e["kind"], e["type"]) in queries and num(e["value"]) and e["value"] != 0
                and (e["type"] != "FLAG" or e["value"] == 1) and integer(e["id"], 0, 1000000000)
                and isinstance(e["slot"], str))
        src = e["source"]
        require((src == "equipment" and e["id"] > 0 and items.get(e["slot"]) == e["id"])
                or (src == "tree" and not e["slot"] and e["id"] in nodes)
                or (src == "jewel" and not e["slot"] and e["id"] in jewels)
                or (src in ("base", "unattributed") and not e["slot"] and e["id"] == 0)
                or (not e["slot"] and e["id"] == 0 and (src, e["kind"], e["type"]) in
                    (("derived_strength", "Life", "BASE"), ("configured_fortification", "DamageTakenWhenHit", "MORE"),
                     ("configured_ground", "LifeRegenPercent", "BASE"))))


def validate_scaling(value, graph, mechanics, tree_defence=None):
    """Validate the fixed native-evidence projection; never infer contribution or uptime."""
    def require(ok):
        if not ok:
            raise ProbeError("report_schema")
    def fields(v, names):
        return isinstance(v, dict) and set(v) == set(names.split())
    def integer(v, lo, hi):
        return type(v) is int and lo <= v <= hi
    def num(v):
        return type(v) in (int, float) and -1e12 < v < 1e12
    def array(v, cap):
        return isinstance(v, list) and len(v) <= cap
    require(isinstance(value, dict) and integer(value.get("version"), 1, 1))
    if value.get("status") == "unavailable":
        require(fields(value, "version status reason") and value["reason"] in
                ("fixture", "capture", "capture_context", "reconciliation", "validation", "not_captured"))
        return
    require(fields(value, "version status uptime fixturePassed fixtureTotal strength rows links resources issues")
            and value["status"] == "partial" and value["uptime"] == "unverified"
            and integer(value["fixturePassed"], 36, 36) and integer(value["fixtureTotal"], 36, 36)
            and num(value["strength"]) and value["strength"] >= 0
            and array(value["rows"], 256) and array(value["links"], 1)
            and array(value["resources"], 24) and len(value["resources"]) == len(graph["skills"])
            and mechanics["complete"] == 1)
    sections = ("strength_modifiers", "attack_transfer", "damage_restrictions", "chaos_scaling",
                "ring_copy", "skill_identity", "resource_identity")
    require(array(value["issues"], 7) and all(isinstance(i, str) and i in sections for i in value["issues"])
            and len(set(value["issues"])) == len(value["issues"]))
    failed = set(value["issues"])
    require("ring_copy" not in failed or not value["links"])
    def row_section(kind):
        if kind.startswith("deny_"):
            return "damage_restrictions"
        if kind.startswith(("chaos_", "convert_", "gain_")):
            return "chaos_scaling"
        if kind in ("iron_will", "strength_attack_transfer") or kind.startswith("spell_to_attack"):
            return "attack_transfer"
        return "strength_modifiers"
    groups = {"actor": ("strength_flat", "strength_inc", "strength_more", "strength_ratio"),
              "per": ("strength_damage", "strength_block", "chaos_min_per_str", "chaos_max_per_str"),
              "flag": ("iron_will", "spell_to_attack", "deny_physical", "deny_fire", "deny_cold",
                       "deny_lightning", "deny_chaos", "deny_all"),
              "ratio": ("spell_to_attack_ratio",), "derived": ("strength_attack_transfer",),
              "conversion": tuple("convert_" + d for d in ("physical", "fire", "cold", "lightning")),
              "gain": tuple("gain_" + d for d in ("physical", "fire", "cold", "lightning"))}
    kinds = {name: group for group, names in groups.items() for name in names}
    items = {item["slot"]: item["itemId"] for item in graph["items"]}
    for e in value["rows"]:
        require((fields(e, "kind scope value divisor slot itemId")
                 or fields(e, "kind scope value divisor slot itemId sourceKind sourceId")) and isinstance(e["kind"], str)
                and e["kind"] in kinds and row_section(e["kind"]) not in failed
                and e["scope"] in ("actor", "main", "hand1", "hand2")
                and num(e["value"]) and e["value"] != 0 and num(e["divisor"])
                and isinstance(e["slot"], str) and integer(e["itemId"], 0, 1000000)
                and ((e["slot"] == "" and e["itemId"] == 0)
                     or (e["slot"] != "" and e["itemId"] > 0 and items.get(e["slot"]) == e["itemId"])))
        k, scope = kinds[e["kind"]], e["scope"]
        if "sourceKind" in e:
            source, ident = e["sourceKind"], e["sourceId"]
            require(e["slot"] == "" and e["itemId"] == 0
                    and k not in ("conversion", "gain", "derived")
                    and integer(ident, 0, 1000000000))
            td = tree_defence if isinstance(tree_defence, dict) and tree_defence.get("status") == "partial" else {}
            require((source == "base" and ident == 0)
                    or (source == "tree" and ident > 0 and any(n["id"] == ident for n in td.get("nodes", [])))
                    or (source == "jewel" and ident > 0 and any(j["socket"] == ident for j in td.get("jewels", []))))
        require((e["divisor"] > 0 if k == "per" else e["divisor"] == 0)
                and (k != "actor" or scope == "actor")
                and (k != "flag" or (scope == "main" and e["value"] == 1))
                and (k not in ("conversion", "gain", "derived") or e["itemId"] == 0)
                and (k != "conversion" or (0 < e["value"] <= 100 and scope != "actor"))
                and (k != "gain" or (e["value"] > 0 and scope != "actor"))
                and (k != "ratio" or (scope == "main" and e["value"] > 0))
                and (k != "derived" or scope == "main")
                and (e["kind"] != "strength_block" or scope == "actor")
                and (e["kind"] != "strength_damage" or scope == "main")
                and (e["kind"] not in ("chaos_min_per_str", "chaos_max_per_str") or scope != "actor"))
    for e in value["links"]:
        require(fields(e, "kind slot itemId partnerSlot partnerId copyCount") and e["kind"] == "ring_reflection"
                and e["slot"] in ("Ring 1", "Ring 2") and e["partnerSlot"] == ("Ring 2" if e["slot"] == "Ring 1" else "Ring 1")
                and integer(e["itemId"], 1, 1000000) and integer(e["partnerId"], 1, 1000000)
                and e["itemId"] != e["partnerId"] and items.get(e["slot"]) == e["itemId"]
                and items.get(e["partnerSlot"]) == e["partnerId"] and integer(e["copyCount"], 1, 256))
    seen = set()
    unmatched = False
    for i, e in enumerate(value["resources"], 1):
        require(fields(e, "skill row state slot itemId role") and integer(e["skill"], i, i)
                and integer(e["row"], 0, len(mechanics["rows"])) and integer(e["itemId"], 0, 1000000)
                and (e["row"] == 0 or e["row"] not in seen))
        expected = dict(skill=i, row=e["row"], state="unresolved", slot="", itemId=0, role="unknown")
        if e["row"]:
            require("skill_identity" not in failed)
            seen.add(e["row"])
            row = mechanics["rows"][e["row"] - 1]
            skill = graph["skills"][i - 1]
            require(row["main"] == skill["main"])
            if skill["state"] == "disabled":
                expected["state"] = "disabled"
            elif row["manaException"] == 0 and row["sourceSlot"] == 0:
                expected["state"] = "absent"
            elif (row["manaException"] == 1 and row["triggered"] == 0 and row["sourceSlot"] in (1, 2)
                  and num(row.get("ManaCost")) and row["ManaCost"] >= 0
                  and num(row.get("ManaCostPayablePool")) and row["ManaCostPayablePool"] >= 0):
                slot = "Weapon " + str(row["sourceSlot"])
                if items.get(slot, 0) > 0:
                    expected.update(state="applied", slot=slot, itemId=items[slot])
                    if row["manaReason"] == 2 and row["ManaCost"] > row["ManaCostPayablePool"]:
                        expected["role"] = "build_enabling_provisional"
        else:
            unmatched = True
        require(e == expected)
    require(unmatched == ("resource_identity" in failed))


def validate_dependencies(value, metrics, context, mechanics, resources):
    """Strict, bounded, private diagnostic graph; partial is never a viability pass."""
    def require(ok):
        if not ok:
            raise ProbeError("report_schema")
    def fields(v, keys):
        return isinstance(v, dict) and set(v) == set(keys.split())
    def integer(v, lo, hi):
        return type(v) is int and lo <= v <= hi
    def number(v):
        return type(v) in (int, float) and 0 <= v < 1e12
    def token(v):
        return isinstance(v, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,160}", v) is not None
    def array(v, limit):
        return isinstance(v, list) and len(v) <= limit
    require(isinstance(value, dict) and integer(value.get("version"), 1, 1))
    if value.get("status") == "unavailable":
        require(fields(value, "version status reason") and value["reason"] in
                ("fixture", "capture", "validation", "reconciliation", "not_captured"))
        return value
    require(fields(value, "version status fixturePassed fixtureTotal graph expansion treeDefence conditions") and value["status"] == "captured"
            and integer(value["fixturePassed"], 34, 34) and integer(value["fixtureTotal"], 34, 34))
    g = value["graph"]
    require(fields(g, "version coverage uptime items skills edges") and integer(g["version"], 1, 1)
            and g["coverage"] == "partial" and g["uptime"] == "unverified"
            and array(g["items"], 11) and array(g["skills"], 24) and len(g["skills"]) > 0
            and array(g["edges"], 400))
    slots = ("Weapon 1", "Weapon 2", "Helmet", "Body Armour", "Gloves", "Boots",
             "Amulet", "Ring 1", "Ring 2", "Ring 3", "Belt")
    items, seen, mains, expected = {}, set(), [], 0
    for item in g["items"]:
        require(fields(item, "slot itemId") and item["slot"] in slots
                and item["slot"] not in items and integer(item["itemId"], 0, 1000000))
        items[item["slot"]] = item["itemId"]
    for i, skill in enumerate(g["skills"], 1):
        require(fields(skill, "id part main state effects") and token(skill["id"])
                and integer(skill["part"], 1, 100) and integer(skill["main"], 0, 1)
                and skill["state"] in ("disabled", "selected")
                and array(skill["effects"], 16) and len(skill["effects"]) > 0)
        if skill["main"]:
            mains.append(i)
        expected += len(skill["effects"]) + 1
        for j, effect in enumerate(skill["effects"]):
            require(fields(effect, "id support") and token(effect["id"])
                    and integer(effect["support"], int(j > 0), int(j > 0))
                    and (j != 0 or effect["id"] == skill["id"]))
    require(len(mains) == 1 and len(g["edges"]) == expected)
    require(context.get("status") == "captured" and mechanics["complete"] == 1
            and len(g["skills"]) == metrics["AIResourceSkillCount"] == metrics["AIResourceCalculatedCount"]
            == len(mechanics["rows"]))
    independent = [row for row in mechanics["rows"] if row["main"] == 1]
    main = mains[0]
    require(len(independent) == 1 and independent[0]["skill"] == context["skill"]
            and g["skills"][main - 1]["part"] == context["part"])
    row = independent[0]
    for e in g["edges"]:
        require((fields(e, "kind skill effect state role slot itemId value position group pool")
                 or (fields(e, "kind skill effect state role slot itemId value position group pool reason")
                     and e["kind"] == "socket_quality" and e["state"] == "unresolved"
                     and e["reason"] in ("mapping_unavailable", "position_unmatched", "source_disabled",
                                          "item_unmatched", "socket_missing", "gem_config_missing",
                                          "gem_colour_unknown", "bonus_unavailable", "native_quality_missing",
                                          "quality_mismatch", "non_gem_zero")))
                and e["kind"] in ("mana_exception", "socket_quality")
                and integer(e["skill"], 1, len(g["skills"])) and number(e["value"]) and number(e["pool"])
                and integer(e["itemId"], 0, 1000000) and integer(e["position"], 0, 12)
                and integer(e["group"], 0, 100))
        skill = g["skills"][e["skill"] - 1]
        socket = e["kind"] == "socket_quality"
        require(integer(e["effect"], 1 if socket else 0, len(skill["effects"]) if socket else 0))
        key = (e["kind"], e["skill"], e["effect"])
        require(key not in seen and (skill["state"] == "disabled") == (e["state"] == "disabled"))
        seen.add(key)
        if e["state"] == "applied" or (socket and e["state"] == "absent"):
            require(e["slot"] in slots and e["itemId"] != 0 and items.get(e["slot"]) == e["itemId"])
            if socket:
                require(e["position"] > 0 and e["group"] > 0 and e["pool"] == 0
                        and (e["value"] > 0) == (e["state"] == "applied") and e["role"] == "unknown")
            else:
                require(skill["main"] == 1 and e["position"] == 0 and e["group"] == 0
                        and e["slot"] in slots[:2] and e["role"] in ("unknown", "build_enabling_provisional")
                        and (e["role"] == "build_enabling_provisional") == (e["value"] > e["pool"])
                        and row["manaException"] == 1 and row["sourceSlot"] == slots.index(e["slot"]) + 1
                        and row["triggered"] == 0 and row.get("ManaCost") == resources.get("ManaCost") == e["value"]
                        and row.get("ManaCostPayablePool") == resources.get("ManaCostPayablePool") == e["pool"])
        else:
            require(e["state"] in ("disabled", "unresolved", "absent")
                    and (e["state"] != "absent" or (skill["main"] == 1 and row["manaException"] == 0 and row["sourceSlot"] == 0))
                    and e["slot"] == "" and e["itemId"] == e["value"] == e["position"] == e["group"] == e["pool"] == 0
                    and e["role"] == "unknown")
    validate_tree_defence(value["treeDefence"], g)
    validate_scaling(value["expansion"], g, mechanics, value["treeDefence"])
    validate_conditions(value["conditions"], g, value["treeDefence"], context)
    return value


def validate_report(value):
    if not isinstance(value, dict) or type(value.get("version")) is not int or value["version"] != 1:
        raise ProbeError("report_schema")
    if value.get("status") == "probe_failed":
        if (set(value) not in ({"version", "status", "phase", "line"},
                               {"version", "status", "phase", "line", "module"})
                or value["phase"] not in PHASES):
            raise ProbeError("report_schema")
        if "module" in value and (not isinstance(value["module"], str)
                or not re.fullmatch(r"[A-Za-z0-9_]{1,60}\.lua", value["module"])):
            raise ProbeError("report_schema")
        if type(value["line"]) is not int or not 0 <= value["line"] <= 1000000:
            raise ProbeError("report_schema")
        return value
    if set(value) != {"version", "status", "mode", "level", "metrics", "context", "resources", "mechanics", "dependencies"} or value.get("status") != "probe_ok":
        raise ProbeError("report_schema")
    if value["mode"] != "EFFECTIVE" or type(value["level"]) is not int or not 1 <= value["level"] <= 100:
        raise ProbeError("report_schema")
    validate_context(value["context"])
    validate_resources(value["resources"])
    metrics = value["metrics"]
    if not isinstance(metrics, dict) or set(metrics) != METRICS:
        raise ProbeError("report_schema")
    if any(type(v) not in (int, float) or not math.isfinite(v) for v in metrics.values()):
        raise ProbeError("report_schema")
    if metrics["CombinedDPS"] <= 0 or metrics["TotalEHP"] <= 0:
        raise ProbeError("report_schema")
    if metrics["AIAssessmentPreservation"] != 7 or metrics["AIAssessmentReferenceMet"] != 1:
        raise ProbeError("report_schema")
    validate_mechanics(value["mechanics"], metrics)
    validate_dependencies(value["dependencies"], metrics, value["context"], value["mechanics"], value["resources"])
    return value


def git(root, *args):
    return subprocess.run(
        ["git", "-C", str(root), *args], check=True, capture_output=True,
        timeout=30, stdin=subprocess.DEVNULL,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    ).stdout


def stage_checkout(root, scratch, commit):
    archive = scratch / "source.tar"
    # Export the exact committed source/runtime; ignore untracked live settings.
    subprocess.run(
        ["git", "-C", str(root), "archive", "--format=tar", "-o", str(archive),
         commit, "src", "runtime", "manifest.xml"],
        check=True, timeout=240, stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    if archive.stat().st_size > MAX_ARCHIVE:
        raise ProbeError("archive_limit")
    total = 0
    seen = set()
    with tarfile.open(archive, "r:") as source:
        for member in source:
            p = PurePosixPath(member.name)
            if not p.parts or p.is_absolute() or any(x in ("", ".", "..") or ":" in x or "\\" in x for x in p.parts):
                raise ProbeError("archive_path")
            if p.parts[0] not in {"src", "runtime", "manifest.xml"}:
                raise ProbeError("archive_path")
            key = str(p).casefold()
            if key in seen or not (member.isdir() or member.isfile()):
                raise ProbeError("archive_entry")
            seen.add(key)
            target = scratch.joinpath(*p.parts)
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            total += member.size
            if total > MAX_ARCHIVE:
                raise ProbeError("archive_limit")
            target.parent.mkdir(parents=True, exist_ok=True)
            with source.extractfile(member) as inp, target.open("xb") as out:
                shutil.copyfileobj(inp, out)
    archive.unlink()
    # Never allow a tracked first-run marker to trigger updater execution.
    if (scratch / "src" / "first.run").exists():
        raise ProbeError("first_run_marker")
    (scratch / "private" / "Builds").mkdir(parents=True)
    (scratch / "private" / "Path of Building" / "Builds").mkdir(parents=True)
    if not (scratch / "runtime" / "lua51.dll").is_file():
        raise ProbeError("runtime_missing")


def lua_worker():
    # Parent launches this fixed entry point with cwd set to disposable src.
    src = Path.cwd()
    scratch = src.parent
    runtime = scratch / "runtime"
    if src.name != "src" or not (scratch / "reference-input.xml").is_file() or not (scratch / "private").is_dir():
        raise ProbeError("worker_directory")
    def stage(name):
        (scratch / "worker-stage.txt").write_text(name, encoding="ascii")
    stage("dll")
    # Check architecture before loading a DLL.
    dllpath = runtime / "lua51.dll"
    with dllpath.open("rb") as handle:
        if handle.read(2) != b"MZ":
            raise ProbeError("runtime_format")
        handle.seek(0x3C)
        offset = struct.unpack("<I", handle.read(4))[0]
        handle.seek(offset)
        if handle.read(4) != b"PE\0\0":
            raise ProbeError("runtime_format")
        machine = struct.unpack("<H", handle.read(2))[0]
    if machine != (0x8664 if ctypes.sizeof(ctypes.c_void_p) == 8 else 0x014C):
        raise ProbeError("runtime_architecture")
    with os.add_dll_directory(str(runtime)):
        dll = ctypes.CDLL(str(dllpath))
        def bind(name, result, *params):
            fn = getattr(dll, name)
            fn.restype, fn.argtypes = result, params
            return fn
        ptr, integer = ctypes.c_void_p, ctypes.c_int
        new = bind("luaL_newstate", ptr)
        libs = bind("luaL_openlibs", None, ptr)
        close = bind("lua_close", None, ptr)
        push = bind("lua_pushlstring", None, ptr, ctypes.c_char_p, ctypes.c_size_t)
        setfield = bind("lua_setfield", None, ptr, integer, ctypes.c_char_p)
        load = bind("luaL_loadfile", integer, ptr, ctypes.c_char_p)
        call = bind("lua_pcall", integer, ptr, integer, integer, integer)
        string = bind("lua_tolstring", ptr, ptr, integer, ctypes.POINTER(ctypes.c_size_t))
        state = new()
        if not state:
            raise ProbeError("runtime_state")
        try:
            libs(state)
            marker = b"reference-probe-v1"
            push(state, marker, len(marker))
            setfield(state, -10002, b"AI_REFERENCE_ISOLATED_WORKER")
            stage("lua")
            if load(state, b"Modules/AIReferenceWorker.lua") or call(state, 0, 1, 0):
                raise ProbeError("lua_execution")
            length = ctypes.c_size_t()
            result = string(state, -1, ctypes.byref(length))
            if not result or not 0 < length.value <= MAX_REPORT:
                raise ProbeError("report_size")
            report = validate_report(json.loads(ctypes.string_at(result, length.value)))
        finally:
            stage("close")
            close(state)
    stage("report")
    with (scratch / "reference-result.json").open("x", encoding="utf-8") as out:
        json.dump(report, out, allow_nan=False)


def probe(reference, expected_commit):
    if os.name != "nt":
        raise ProbeError("windows_required")
    root = Path(__file__).resolve().parent.parent
    commit = git(root, "rev-parse", "HEAD").decode("ascii").strip()
    if not re.fullmatch(r"[0-9a-f]{40}", commit) or not commit.startswith(expected_commit.lower()):
        raise ProbeError("source_commit")
    if git(root, "status", "--porcelain", "--untracked-files=no"):
        raise ProbeError("source_dirty")
    path = Path(reference).resolve(strict=True)
    if path.suffix.lower() != ".xml" or not path.is_file() or str(path).startswith("\\\\"):
        raise ProbeError("reference_path")
    raw = read_xml(path)
    with tempfile.TemporaryDirectory(prefix="pob-reference-") as directory:
        scratch = Path(directory)
        if shutil.disk_usage(scratch).free < 3 * 1024**3:
            raise ProbeError("scratch_space")
        stage_checkout(root, scratch, commit)
        prepare_jewel_tables(scratch)
        (scratch / "reference-input.xml").write_bytes(raw)
        # Child receives no mailbox, account, proxy or user-specific variables.
        env = {k: os.environ[k] for k in ("SystemRoot", "WINDIR") if k in os.environ}
        env.update({"TEMP": str(scratch), "TMP": str(scratch), "LOCALAPPDATA": str(scratch / "private"),
                    "APPDATA": str(scratch / "private"), "USERPROFILE": str(scratch / "private"),
                    "PATH": str(scratch / "runtime")})
        child = subprocess.run(
            [sys.executable, "-I", "-B", str(Path(__file__).resolve()), "--worker"],
            cwd=scratch / "src", env=env, timeout=240,
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        output = scratch / "reference-result.json"
        if child.returncode or not output.is_file():
            raise ProbeError(worker_exit_code(scratch, child.returncode))
        if not 0 < output.stat().st_size <= MAX_REPORT:
            raise ProbeError("report_size")
        report = validate_report(json.loads(output.read_text(encoding="utf-8")))
        if read_xml(path) != raw or git(root, "rev-parse", "HEAD").decode("ascii").strip() != commit:
            raise ProbeError("source_changed")
        # Local diagnostics only, no path, raw XML, upload, or performance targets.
        report["sourceCommit"] = commit
        report["inputBytes"] = len(raw)
        report["inputSHA256"] = hashlib.sha256(raw).hexdigest()
        report["authoritativeTargets"] = False
        return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference")
    parser.add_argument("--expected-commit")
    parser.add_argument("--worker", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    try:
        if args.worker and not args.reference and not args.expected_commit:
            lua_worker()
            return 0
        if args.worker or not args.reference or not re.fullmatch(r"[0-9a-fA-F]{7,40}", args.expected_commit or ""):
            parser.error("--reference and --expected-commit required")
        result = probe(args.reference, args.expected_commit)
        print(json.dumps(result, allow_nan=False, indent=2))
        return 0 if result["status"] == "probe_ok" else 1
    except ProbeError as exc:
        print(json.dumps({"status": "probe_failed", "code": str(exc)}))
    except subprocess.TimeoutExpired:
        print('{"status":"probe_failed","code":"timeout"}')
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError, struct.error):
        print('{"status":"probe_failed","code":"host_unavailable"}')
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
