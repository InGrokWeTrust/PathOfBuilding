"""Offline dependency receipt schema tests. No native worker or private data."""
import copy
import unittest

from ai_reference_probe import ProbeError, validate_dependencies


class ReferenceDependencyTests(unittest.TestCase):
    def fixture(self):
        graph = {"version": 1, "coverage": "partial", "uptime": "unverified",
                 "items": [{"slot": "Weapon 2", "itemId": 7}],
                 "skills": [{"id": "AttackFixture", "part": 1, "main": 1, "state": "selected",
                             "effects": [{"id": "AttackFixture", "support": 0}]}],
                 "edges": [{"kind": "socket_quality", "skill": 1, "effect": 1, "state": "unresolved",
                            "role": "unknown", "slot": "", "itemId": 0, "value": 0, "position": 0, "group": 0, "pool": 0},
                           {"kind": "mana_exception", "skill": 1, "effect": 0, "state": "applied",
                            "role": "build_enabling_provisional", "slot": "Weapon 2", "itemId": 7,
                            "value": 73, "position": 0, "group": 0, "pool": 46}]}
        return ({"version": 1, "status": "captured", "fixturePassed": 34, "fixtureTotal": 34, "graph": graph,
                 "expansion": {"version": 1, "status": "unavailable", "reason": "not_captured"},
                 "treeDefence": {"version": 1, "status": "unavailable", "reason": "not_captured"},
                 "conditions": {"version": 1, "status": "unavailable", "reason": "not_captured"}},
                {"AIResourceSkillCount": 1, "AIResourceCalculatedCount": 1},
                {"status": "captured", "skill": "Fixture", "part": 1},
                {"complete": 1, "rows": [{"main": 1, "skill": "Fixture", "manaException": 1,
                                           "sourceSlot": 2, "triggered": 0, "ManaCost": 73, "ManaCostPayablePool": 46, "manaReason": 2}]},
                {"ManaCost": 73, "ManaCostPayablePool": 46})

    def test_valid_partial(self):
        args = self.fixture()
        self.assertEqual(validate_dependencies(*args), args[0])

    def test_unavailable_is_not_a_pass(self):
        _, *rest = self.fixture()
        value = {"version": 1, "status": "unavailable", "reason": "capture"}
        self.assertEqual(validate_dependencies(value, *rest), value)
        for bad in (None, dict(value, raw="private"), dict(value, reason="path"), dict(value, version=True)):
            with self.subTest(bad=bad), self.assertRaises(ProbeError):
                validate_dependencies(bad, *rest)

    def test_malformed_and_unreconciled(self):
        changes = [
            lambda a: a[0].update(fixturePassed=33),
            lambda a: a[0]["graph"].update(coverage="complete"),
            lambda a: a[0]["graph"].update(uptime="sustained"),
            lambda a: a[0]["graph"]["items"].append({"slot": "Weapon 2", "itemId": 9}),
            lambda a: a[0]["graph"]["items"][0].update(raw="private"),
            lambda a: a[0]["graph"]["skills"][0].update(id="C:/private"),
            lambda a: a[0]["graph"]["skills"][0].update(main=True),
            lambda a: a[0]["graph"]["edges"].__setitem__(0, copy.deepcopy(a[0]["graph"]["edges"][1])),
            lambda a: a[0]["graph"]["edges"][1].update(itemId=9),
            lambda a: a[0]["graph"]["edges"][1].update(value=float("nan")),
            lambda a: a[0]["graph"]["edges"][1].update(role="replaceable"),
            lambda a: a[0]["graph"]["edges"][1].update(effect=False),
            lambda a: a[1].update(AIResourceCalculatedCount=2),
            lambda a: a[2].update(part=2),
            lambda a: a[3].update(complete=0),
            lambda a: a[3]["rows"][0].update(sourceSlot=1),
            lambda a: a[3]["rows"][0].update(triggered=1),
            lambda a: a[4].update(ManaCost=72),
        ]
        for i, change in enumerate(changes):
            args = self.fixture()
            change(args)
            with self.subTest(case=i), self.assertRaises(ProbeError):
                validate_dependencies(*args)

    def test_expansion_native_evidence_and_reconciliation(self):
        args = self.fixture()
        g = args[0]["graph"]
        g["items"].extend([{"slot": "Boots", "itemId": 8}, {"slot": "Ring 1", "itemId": 9},
                           {"slot": "Ring 2", "itemId": 10}])
        expansion = {"version": 1, "status": "partial", "uptime": "unverified", "fixturePassed": 36,
                     "fixtureTotal": 36, "strength": 2000, "issues": [],
                     "rows": [{"kind": "chaos_max_per_str", "scope": "hand1", "value": 2250, "divisor": 80,
                               "slot": "Boots", "itemId": 8},
                              {"kind": "convert_physical", "scope": "main", "value": 50, "divisor": 0,
                               "slot": "", "itemId": 0}],
                     "links": [{"kind": "ring_reflection", "slot": "Ring 2", "itemId": 10,
                                "partnerSlot": "Ring 1", "partnerId": 9, "copyCount": 3}],
                     "resources": [{"skill": 1, "row": 1, "state": "applied", "slot": "Weapon 2",
                                    "itemId": 7, "role": "build_enabling_provisional"}]}
        args[0]["expansion"] = expansion
        self.assertEqual(validate_dependencies(*args), args[0])
        changes = [
            lambda v: v.update(uptime="sustained"),
            lambda v: v.update(strength=True),
            lambda v: v["rows"][0].update(itemId=7),
            lambda v: v["rows"][0].update(divisor=0),
            lambda v: v["rows"][0].update(raw="private"),
            lambda v: v["rows"][1].update(value=101),
            lambda v: v["links"][0].update(partnerId=10),
            lambda v: v["resources"][0].update(row=0),
            lambda v: v["resources"][0].update(role="replaceable"),
            lambda v: v["resources"][0].update(key="private"),
            lambda v: v.update(issues=["private"]),
            lambda v: v.update(issues=["chaos_scaling"]),
            lambda v: v.update(issues=["ring_copy"]),
            lambda v: v.update(issues=["skill_identity"]),
            lambda v: v.update(issues=["resource_identity"]),
            lambda v: v.update(issues=["attack_transfer", "attack_transfer"]),
        ]
        for i, change in enumerate(changes):
            broken = copy.deepcopy(args)
            change(broken[0]["expansion"])
            with self.subTest(case=i), self.assertRaises(ProbeError):
                validate_dependencies(*broken)

        partial = copy.deepcopy(args)
        e = partial[0]["expansion"]
        e["issues"] = ["attack_transfer", "skill_identity", "resource_identity"]
        e["resources"][0].update(row=0, state="unresolved", slot="", itemId=0, role="unknown")
        self.assertEqual(validate_dependencies(*partial), partial[0])
        e["issues"].remove("resource_identity")
        with self.assertRaises(ProbeError):
            validate_dependencies(*partial)

    def test_socket_diagnostic_is_bounded(self):
        args = self.fixture()
        edge = args[0]["graph"]["edges"][0]
        edge["reason"] = "non_gem_zero"
        self.assertEqual(validate_dependencies(*args), args[0])
        for reason in ("raw private text", None, 42, "not_applicable"):
            broken = copy.deepcopy(args)
            broken[0]["graph"]["edges"][0]["reason"] = reason
            with self.assertRaises(ProbeError):
                validate_dependencies(*broken)
        broken = copy.deepcopy(args)
        broken[0]["graph"]["edges"][1]["reason"] = "non_gem_zero"
        with self.assertRaises(ProbeError):
            validate_dependencies(*broken)

    def test_source_attribution_exact_namespace(self):
        args = self.fixture()
        types = ("Physical", "Fire", "Cold", "Lightning", "Chaos")
        args[0]["treeDefence"] = {
            "version": 1, "status": "partial", "uptime": "unverified", "fixturePassed": 24, "fixtureTotal": 24,
            "nodes": [{"id": 2, "kind": "Normal", "ascendancy": "none", "granted": 0, "clusterSocket": 0,
                       "mastery": 0, "tattoo": 0, "runegraft": 0, "conquered": 0},
                      {"id": 3, "kind": "Socket", "ascendancy": "none", "granted": 0, "clusterSocket": 0,
                       "mastery": 0, "tattoo": 0, "runegraft": 0, "conquered": 0}],
            "jewels": [{"socket": 3, "itemId": 9, "kind": "ordinary"}],
            "defence": [{"kind": "ChaosResist", "value": -10}],
            "shifts": [{"mode": mode, "from": a, "to": b, "value": 100 if a == b else 0}
                       for mode in ("hit", "dot") for a in types for b in types],
            "modifiers": [{"kind": "FireResistMax", "type": "BASE", "value": 75, "source": "base", "id": 0, "slot": ""}],
            "issues": []}
        row = dict(kind="strength_flat", scope="actor", value=10, divisor=0, slot="", itemId=0)
        args[0]["expansion"] = {
            "version": 1, "status": "partial", "uptime": "unverified", "fixturePassed": 36, "fixtureTotal": 36,
            "strength": 30, "issues": [],
            "rows": [dict(row, sourceKind="tree", sourceId=2), dict(row, sourceKind="jewel", sourceId=3),
                     dict(row, sourceKind="base", sourceId=0)],
            "links": [],
            "resources": [{"skill": 1, "row": 1, "state": "applied", "slot": "Weapon 2",
                           "itemId": 7, "role": "build_enabling_provisional"}]}
        self.assertEqual(validate_dependencies(*args), args[0])
        changes = (
            lambda v: v["expansion"]["rows"][0].update(sourceId=99),
            lambda v: v["expansion"]["rows"][1].update(sourceId=9),
            lambda v: v["expansion"]["rows"][2].update(sourceId=1),
            lambda v: v["expansion"]["rows"][0].update(sourceKind="raw"),
            lambda v: v["expansion"]["rows"][0].update(sourceId=True),
            lambda v: v["expansion"]["rows"][0].update(slot="Weapon 2", itemId=7),
            lambda v: v["expansion"]["rows"][0].pop("sourceId"),
            lambda v: v["expansion"]["rows"][0].update(kind="strength_attack_transfer", scope="main"),
            lambda v: v["treeDefence"]["modifiers"][0].update(id=2),
            lambda v: v.update(treeDefence={"version": 1, "status": "unavailable", "reason": "not_captured"}))
        for i, change in enumerate(changes):
            broken = copy.deepcopy(args)
            change(broken[0])
            with self.subTest(case=i), self.assertRaises(ProbeError):
                validate_dependencies(*broken)

    def test_tree_defence_inventory(self):
        args = self.fixture()
        types = ("Physical", "Fire", "Cold", "Lightning", "Chaos")
        value = {"version": 1, "status": "partial", "uptime": "unverified", "fixturePassed": 24, "fixtureTotal": 24,
                 "nodes": [{"id": 1, "kind": "Socket", "ascendancy": "none", "granted": 0, "clusterSocket": 0,
                            "mastery": 0, "tattoo": 0, "runegraft": 0, "conquered": 0}],
                 "jewels": [{"socket": 1, "itemId": 9, "kind": "cluster"}],
                 "defence": [{"kind": "ChaosResist", "value": -10}],
                 "shifts": [{"mode": mode, "from": a, "to": b, "value": 100 if a == b else 0}
                            for mode in ("hit", "dot") for a in types for b in types],
                 "modifiers": [{"kind": "BlockChance", "type": "BASE", "value": 3, "source": "jewel", "id": 1, "slot": ""}],
                 "issues": []}
        args[0]["treeDefence"] = value
        self.assertEqual(validate_dependencies(*args), args[0])
        for change in (lambda v: v["nodes"][0].update(raw="private"),
                       lambda v: v["nodes"][0].update(runegraft=True),
                       lambda v: v["jewels"][0].update(socket=2),
                       lambda v: v["shifts"].pop(),
                       lambda v: v["shifts"][0].update(value=-1),
                       lambda v: v["modifiers"][0].update(id=2),
                       lambda v: v["modifiers"][0].update(kind="private"),
                       lambda v: v.update(issues=["nodes"]),
                       lambda v: v.update(issues=["private"]),
                       lambda v: v.update(uptime="sustained")):
            broken = copy.deepcopy(args)
            change(broken[0]["treeDefence"])
            with self.assertRaises(ProbeError):
                validate_dependencies(*broken)
        value["shifts"] = []
        value["issues"] = ["shifts"]
        self.assertEqual(validate_dependencies(*args), args[0])

    def test_conditional_inventory(self):
        args = self.fixture()
        args[2].update(flasks=1, power=0, frenzy=0, endurance=0, rage=0)
        value = {"version": 1, "status": "partial", "uptime": "unverified", "fixturePassed": 25, "fixtureTotal": 25,
                 "auras": [{"skill": 1, "disabled": 0, "selfMerged": 1, "effect": 1.5, "disableFlag": 0, "enableFlag": 1}],
                 "reservation": [], "pools": [], "flasks": [{"slot": 1, "itemId": 9, "evaluated": 1, "factor": 1.2,
                    "duration": 4, "chargesMax": 60, "chargesUsed": 20}], "conditions": [], "stats": [], "relationships": [],
                 "issues": ["reservation", "conditions"]}
        args[0]["conditions"] = value
        self.assertEqual(validate_dependencies(*args), args[0])
        for change in (lambda v: v.update(uptime="sustained"),
                       lambda v: v["auras"][0].update(disabled=1),
                       lambda v: v["auras"][0].update(effect=float("nan")),
                       lambda v: v["flasks"][0].update(slot=6),
                       lambda v: v["flasks"][0].update(evaluated=True),
                       lambda v: v["flasks"][0].update(raw="private"),
                       lambda v: v.update(issues=["private"]),
                       lambda v: v.update(issues=["flasks", "reservation", "conditions"]),
                       lambda v: v.update(issues=["reservation"])):
            broken = copy.deepcopy(args)
            change(broken[0]["conditions"])
            with self.assertRaises(ProbeError):
                validate_dependencies(*broken)

    def test_residual_native_source_links(self):
        args = self.fixture()
        args[2].update(flasks=0, power=0, frenzy=0, endurance=0, rage=0)
        types = ("Physical", "Fire", "Cold", "Lightning", "Chaos")
        args[0]["treeDefence"] = {
            "version": 1, "status": "partial", "uptime": "unverified", "fixturePassed": 24, "fixtureTotal": 24,
            "nodes": [{"id": 2, "kind": "Notable", "ascendancy": "none", "granted": 1, "clusterSocket": 0,
                       "mastery": 0, "tattoo": 0, "runegraft": 0, "conquered": 0},
                      {"id": 3, "kind": "Socket", "ascendancy": "none", "granted": 0, "clusterSocket": 0,
                       "mastery": 0, "tattoo": 0, "runegraft": 0, "conquered": 0}],
            "jewels": [{"socket": 3, "itemId": 9, "kind": "unique"}],
            "defence": [{"kind": "Life", "value": 100}],
            "shifts": [{"mode": mode, "from": a, "to": b, "value": 100 if a == b else 0}
                       for mode in ("hit", "dot") for a in types for b in types],
            "modifiers": [
                {"kind": "Life", "type": "BASE", "value": 10, "source": "derived_strength", "id": 0, "slot": ""},
                {"kind": "DamageTakenWhenHit", "type": "MORE", "value": -20, "source": "configured_fortification", "id": 0, "slot": ""},
                {"kind": "LifeRegenPercent", "type": "BASE", "value": 5, "source": "configured_ground", "id": 0, "slot": ""}],
            "issues": []}
        args[0]["conditions"] = {
            "version": 1, "status": "partial", "uptime": "unverified", "fixturePassed": 25, "fixtureTotal": 25,
            "auras": [{"skill": 1, "disabled": 0, "selfMerged": 1, "effect": 1.5, "disableFlag": 0, "enableFlag": 1}],
            "reservation": [], "pools": [], "flasks": [], "conditions": [], "stats": [], "relationships": [],
            "issues": ["reservation", "conditions"],
            "sourceLinks": [
                {"kind": "grant", "target": 2, "flag": "", "sources": [{"kind": "equipment", "id": 7, "slot": "Weapon 2"}], "unmatched": 0},
                {"kind": "aura", "target": 1, "flag": "EnableSkill", "sources": [{"kind": "jewel", "id": 3, "slot": ""}], "unmatched": 0}]}
        self.assertEqual(validate_dependencies(*args), args[0])
        changes = (
            lambda v: v["conditions"]["sourceLinks"].pop(),
            lambda v: v["conditions"]["sourceLinks"][0].update(target=3),
            lambda v: v["conditions"]["sourceLinks"][0].update(sources=[{"kind": "tree", "id": 2, "slot": ""}]),
            lambda v: v["conditions"]["sourceLinks"][1].update(flag="DisableSkill"),
            lambda v: v["conditions"]["sourceLinks"][1]["sources"][0].update(id=9),
            lambda v: v["conditions"]["sourceLinks"][1].update(sources=[], unmatched=0),
            lambda v: v["conditions"]["sourceLinks"][1].update(unmatched=True),
            lambda v: v["conditions"]["sourceLinks"].append(v["conditions"]["sourceLinks"][0]),
            lambda v: v["conditions"]["sourceLinks"][0]["sources"].append(v["conditions"]["sourceLinks"][0]["sources"][0]),
            lambda v: v["conditions"]["sourceLinks"][1].update(raw="private"),
            lambda v: v["treeDefence"]["modifiers"][0].update(kind="Armour"),
            lambda v: v["treeDefence"]["modifiers"][1].update(type="INC"),
            lambda v: v["treeDefence"]["modifiers"][2].update(id=3))
        for i, change in enumerate(changes):
            broken = copy.deepcopy(args)
            change(broken[0])
            with self.subTest(case=i), self.assertRaises(ProbeError):
                validate_dependencies(*broken)
        args[0]["conditions"]["sourceLinks"][1].update(sources=[], unmatched=1)
        self.assertEqual(validate_dependencies(*args), args[0])
        args[0]["conditions"].pop("sourceLinks")
        self.assertEqual(validate_dependencies(*args), args[0])

    def test_socket_quality_attributed_to_effect(self):
        args = self.fixture()
        graph = args[0]["graph"]
        graph["items"].append({"slot": "Body Armour", "itemId": 8})
        edge = graph["edges"][0]
        edge.update(state="applied", slot="Body Armour", itemId=8, value=10, position=5, group=1)
        self.assertEqual(validate_dependencies(*args), args[0])
        edge.update(position=0)
        with self.assertRaises(ProbeError):
            validate_dependencies(*args)


if __name__ == "__main__":
    unittest.main()
