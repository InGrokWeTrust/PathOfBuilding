"""Advisory resource scenarios from validated offline PoB skill data."""
import math


def number(value):
    return type(value) in (int, float) and math.isfinite(value) and abs(value) <= 1e12


def nonnegative(value):
    return number(value) and value >= 0


def summarize(report):
    if report.get("status") != "ok" or "skills" not in report:
        return None
    rows, baseline = report["skills"], report["baseline"]
    all_rows = len(rows) == report["skillCount"] and bool(rows)
    calculated = [row for row in rows if row["calculated"] == 1]
    complete = all_rows and len(calculated) == len(rows)
    result = {"version": 1, "skillCount": report["skillCount"],
              "calculatedSkillCount": len(calculated), "resources": {}}
    for resource in ("Mana", "Life", "ES", "Rage"):
        data = {}
        for suffix, label in (("Cost", "oneUseEach"), ("PerSecondCost", "sumNativeRates")):
            values = [row["stats"].get(resource + suffix) for row in calculated]
            known = [v for v in values if nonnegative(v)]
            data[label] = math.fsum(known)
            data[label + "Complete"] = complete and len(known) == len(rows)
        result["resources"][resource] = data
    mana = result["resources"]["Mana"]
    pool = baseline.get("ManaUnreserved")
    payable = baseline.get("ManaCostPayablePool")
    percent_keys = ("ManaPercentCost", "ManaPercentPerSecondCost")
    ordinary_mana = (complete and nonnegative(pool) and nonnegative(payable)
                     and pool == payable and all(
        row["stats"].get("ManaCostPayablePool") == pool and
        all(nonnegative(row["stats"].get(k)) and row["stats"][k] == 0 for k in percent_keys)
        for row in calculated))
    mana["ordinaryManaModelApplicable"] = bool(ordinary_mana)
    if ordinary_mana and mana["oneUseEachComplete"]:
        mana["fullPoolBurstMargin"] = pool - mana["oneUseEach"]
    main = [row for row in calculated if row["main"] == 1]
    main_rate = baseline.get("ManaPerSecondCost")
    consistent = (len(main) == 1 and nonnegative(main_rate) and
                  nonnegative(main[0]["stats"].get("ManaPerSecondCost")) and
                  math.isclose(main_rate, main[0]["stats"]["ManaPerSecondCost"], rel_tol=1e-6, abs_tol=1e-6))
    mana["mainRateConsistent"] = bool(consistent)
    regen = baseline.get("NetManaRegen", baseline.get("ManaRegenRecovery"))
    leech = baseline.get("ManaLeechGainRate")
    if ordinary_mana and consistent and mana["sumNativeRatesComplete"]:
        demand = mana["sumNativeRates"]
        mana["otherSkillsNativeRates"] = max(0, demand - main_rate)
        if number(regen):
            mana["allRatesRegenOnlyMargin"] = regen - demand
            if nonnegative(leech):
                mana["allRatesConfiguredCombatMargin"] = regen + leech - demand
    return result
