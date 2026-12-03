"""Deterministic build assessment from guarded native PoB evidence.

Priorities are diagnostic, not proof of achievable gains or market offers.
No character changes, searches, purchases or assumed free passive points.
"""
from ai_trade_mailbox import BridgeError, ID, finite_number

CORE = {"CombinedDPS", "TotalEHP", "Life", "Mana", "LifeReserved",
        "ManaReserved", "LifeUnreserved", "ManaUnreserved"}
GATES = {
    "AttributeRequirementsMet", "ElementalResistanceCapsMet", "ChaosResistanceCapMet",
    "MainSkillManaAffordable", "AIGemRequirementsMet", "AIGemSocketsMet",
    "AIGemSupportsMet", "AIGemActiveSkillsMet", "AIGemTriggersMet",
    "AIGemMainSkillMet", "AIGemItemsMet", "AIGemResourceActivationMet",
    "AIGemResourceReservationMet", "AIGemResourceStatus", "AIProgressionPointCeilingMet",
}
COUNTS = {"AIGemUnusedCount", "AIResourceSkillCount", "AIResourceCalculatedCount",
          "AIProgressionPointsUsed", "AIProgressionPointCeiling", "AIProgressionPointHeadroom"}
OPTIONAL = {"Str", "Dex", "Int", "ReqStr", "ReqDex", "ReqInt",
            "FireResist", "ColdResist", "LightningResist", "ChaosResist",
            "MissingFireResist", "MissingColdResist", "MissingLightningResist", "MissingChaosResist",
            "AIManaFullPoolBurstMargin", "AIManaAllRatesCombatMargin",
            "AIRecoveryLifeAllRatesCombatMargin", "AIGemResourceLifeBurstMargin",
            "CritChance", "HitChance", "PhysicalMaximumHitTaken", "ChaosMaximumHitTaken"}
REQUIRED = CORE | GATES | {"CharacterLevel", "AIAssessmentPreservation", "AIAssessmentReferenceMet"}


def validate_request(job, league, level):
    if (type(job) is not dict or set(job) != {"version", "kind", "id", "league", "expectedLevel"}
            or type(job["version"]) is not int or job["version"] != 1 or job["kind"] != "assessment"
            or not isinstance(job["id"], str) or not ID.fullmatch(job["id"])
            or job["league"] != league or type(job["expectedLevel"]) is not int
            or not 1 <= job["expectedLevel"] <= level <= 100):
        raise BridgeError("Invalid build assessment request.")
    return job


def priorities(stats):
    """Known failures first, then missing evidence, then advisory opportunities."""
    rows = []
    def add(code, domain, tier, evidence):
        rows.append({"code": code, "domain": domain, "tier": tier,
                     "evidence": {k: stats[k] for k in evidence if k in stats}})
    def check(code, domain, key, evidence=()):
        v = stats.get(key)
        if v != 1:
            add(code, domain, "repair" if v == 0 else "verify", (key, *evidence))
    check("attributes", "equipment", "AttributeRequirementsMet",
          ("Str", "Dex", "Int", "ReqStr", "ReqDex", "ReqInt"))
    check("elemental_resistances", "equipment", "ElementalResistanceCapsMet",
          ("MissingFireResist", "MissingColdResist", "MissingLightningResist"))
    check("sockets", "gems", "AIGemSocketsMet")
    check("skill_requirements", "gems", "AIGemRequirementsMet")
    check("active_skill", "gems", "AIGemMainSkillMet")
    check("supports", "gems", "AIGemSupportsMet")
    check("active_skills", "gems", "AIGemActiveSkillsMet")
    check("triggers", "gems", "AIGemTriggersMet")
    check("equipment_dependencies", "equipment", "AIGemItemsMet")
    check("reservation", "resources", "AIGemResourceReservationMet", ("ManaUnreserved", "LifeUnreserved"))
    check("main_mana", "resources", "MainSkillManaAffordable", ("ManaUnreserved",))
    check("skill_activation", "resources", "AIGemResourceActivationMet")
    check("resource_stress", "resources", "AIGemResourceStatus",
          ("AIManaFullPoolBurstMargin", "AIManaAllRatesCombatMargin",
           "AIRecoveryLifeAllRatesCombatMargin", "AIGemResourceLifeBurstMargin"))
    count, calculated = stats.get("AIResourceSkillCount"), stats.get("AIResourceCalculatedCount")
    if not isinstance(count, int) or count <= 0 or count != calculated:
        add("skill_coverage", "resources", "verify", ("AIResourceSkillCount", "AIResourceCalculatedCount"))
    check("passive_ceiling", "passives", "AIProgressionPointCeilingMet",
          ("AIProgressionPointsUsed", "AIProgressionPointCeiling"))
    chaos = stats.get("ChaosResistanceCapMet")
    if chaos != 1:
        add("chaos_resistance", "equipment", "review" if chaos == 0 else "verify",
            ("ChaosResistanceCapMet", "ChaosResist", "MissingChaosResist"))
    unused = stats.get("AIGemUnusedCount")
    if unused is None:
        add("support_usage", "gems", "verify", ())
    elif unused > 0:
        add("unused_supports", "gems", "review", ("AIGemUnusedCount",))
    if stats.get("AIProgressionPointCeilingMet") == 1 and stats.get("AIProgressionPointHeadroom", 0) > 0:
        add("point_headroom_upper_bound", "passives", "review",
            ("AIProgressionPointsUsed", "AIProgressionPointCeiling", "AIProgressionPointHeadroom"))
    # No universal DPS/EHP targets: ask existing native optimisers to compare
    # candidates even when the baseline has no known hard failures.
    for domain in ("equipment", "passives", "gems"):
        add("evaluate_" + domain, domain, "optimise", ("CombinedDPS", "TotalEHP", "Life"))
    order = {"repair": 0, "verify": 1, "review": 2, "optimise": 3}
    rows.sort(key=lambda row: order[row["tier"]])  # stable policy order
    return {"version": 1, "priorities": rows,
            "repairCount": sum(row["tier"] == "repair" for row in rows),
            "verifyCount": sum(row["tier"] == "verify" for row in rows),
            "recommendationEligible": 0, "marketConfirmed": 0}


def validate_report(report, job):
    def reject():
        raise BridgeError("Invalid guarded build assessment report.")
    common = {"version", "kind", "id", "league", "generatedAt", "status"}
    if (type(report) is not dict or type(report.get("version")) is not int or report["version"] != 1
            or any(report.get(k) != job[k] for k in ("kind", "id", "league"))
            or type(report.get("generatedAt")) is not int or report["generatedAt"] <= 0):
        reject()
    if report.get("status") == "error":
        if set(report) != common | {"reason"} or report["reason"] != "offline calculation unavailable":
            reject()
        return report
    if report.get("status") != "ok" or set(report) != common | {"baseline"}:
        reject()
    s = report["baseline"]
    if (type(s) is not dict or not REQUIRED <= set(s) or set(s) - (REQUIRED | COUNTS | OPTIONAL)
            or any(not finite_number(v) for v in s.values())
            or type(s["CharacterLevel"]) is not int or s["CharacterLevel"] != job["expectedLevel"]
            or type(s["AIAssessmentPreservation"]) is not int or s["AIAssessmentPreservation"] != 7
            or type(s["AIAssessmentReferenceMet"]) is not int or s["AIAssessmentReferenceMet"] != 1
            or any(type(s[k]) is not int or s[k] not in (-1, 0, 1) for k in GATES)
            or any(type(s[k]) is not int or not (-300 if k.endswith("Headroom") else 0) <= s[k] <= 300
                   for k in COUNTS & set(s))):
        reject()
    if all(k in s for k in ("AIResourceSkillCount", "AIResourceCalculatedCount")) and s["AIResourceCalculatedCount"] > s["AIResourceSkillCount"]:
        reject()
    if s["AIProgressionPointCeilingMet"] != -1:
        keys = {"AIProgressionPointsUsed", "AIProgressionPointCeiling", "AIProgressionPointHeadroom"}
        if not keys <= set(s) or s["AIProgressionPointHeadroom"] != s["AIProgressionPointCeiling"] - s["AIProgressionPointsUsed"] or s["AIProgressionPointCeilingMet"] != int(s["AIProgressionPointHeadroom"] >= 0):
            reject()
    return dict(report, assessment=priorities(s))
