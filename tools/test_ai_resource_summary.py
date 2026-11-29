import copy
import unittest
from ai_resource_summary import summarize


def sample():
    def row(name, main, cost, rate, life=0):
        return {"name": name, "main": main, "calculated": 1, "stats": {
            "ManaCost": cost, "ManaPerSecondCost": rate, "ManaCostPayablePool": 243,
            "ManaPercentCost": 0, "ManaPercentPerSecondCost": 0,
            "LifeCost": life, "LifePerSecondCost": life, "ESCost": 0, "ESPerSecondCost": 0}}
    rows = [row("Sunder", 1, 44, 77.5203), row("Immortal Call", 0, 100, 33.3000333),
            row("Warlord's Mark", 0, 62, 15.2618455), row("Intimidating Cry", 0, 18, 2.2446689),
            row("Frostblink", 0, 12, 7.5757576), row("Leap Slam", 0, 0, 0, 36)]
    return {"status": "ok", "skills": rows, "skillCount": len(rows), "baseline": {
        "ManaUnreserved": 243, "ManaCostPayablePool": 243, "ManaPerSecondCost": 77.5203,
        "NetManaRegen": 25.6, "ManaLeechGainRate": 119.2755525}}


class SummaryTests(unittest.TestCase):
    def test_known_scenario(self):
        mana = summarize(sample())["resources"]["Mana"]
        self.assertEqual(mana["oneUseEach"], 236)
        self.assertEqual(mana["fullPoolBurstMargin"], 7)
        self.assertAlmostEqual(mana["allRatesConfiguredCombatMargin"], 8.9729472)
        self.assertAlmostEqual(mana["allRatesRegenOnlyMargin"], -110.3026053)

    def test_missing_rate(self):
        report = sample()
        del report["skills"][0]["stats"]["ManaPerSecondCost"]
        mana = summarize(report)["resources"]["Mana"]
        self.assertFalse(mana["sumNativeRatesComplete"])
        self.assertNotIn("allRatesConfiguredCombatMargin", mana)

    def test_missing_rows(self):
        report = sample()
        report["skillCount"] += 1
        mana = summarize(report)["resources"]["Mana"]
        self.assertFalse(mana["oneUseEachComplete"])
        self.assertNotIn("fullPoolBurstMargin", mana)

    def test_eldritch_battery(self):
        report = sample()
        report["baseline"]["ManaCostPayablePool"] = 300
        mana = summarize(report)["resources"]["Mana"]
        self.assertFalse(mana["ordinaryManaModelApplicable"])
        self.assertNotIn("fullPoolBurstMargin", mana)

    def test_percentage_cost(self):
        report = sample()
        report["skills"][1]["stats"]["ManaPercentCost"] = 5
        self.assertFalse(summarize(report)["resources"]["Mana"]["ordinaryManaModelApplicable"])

    def test_mismatch(self):
        report = sample()
        report["baseline"]["ManaPerSecondCost"] = 10
        mana = summarize(report)["resources"]["Mana"]
        self.assertFalse(mana["mainRateConsistent"])
        self.assertNotIn("allRatesConfiguredCombatMargin", mana)

    def test_no_mutation(self):
        report = sample()
        original = copy.deepcopy(report)
        summarize(report)
        self.assertEqual(report, original)

    def test_legacy(self):
        self.assertIsNone(summarize({"status": "ok"}))
        self.assertIsNone(summarize({"status": "error"}))


if __name__ == "__main__":
    unittest.main()
