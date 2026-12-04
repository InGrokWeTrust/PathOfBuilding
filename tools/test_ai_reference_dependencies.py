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
        return ({"version": 1, "status": "captured", "fixturePassed": 34, "fixtureTotal": 34, "graph": graph},
                {"AIResourceSkillCount": 1, "AIResourceCalculatedCount": 1},
                {"status": "captured", "skill": "Fixture", "part": 1},
                {"complete": 1, "rows": [{"main": 1, "skill": "Fixture", "manaException": 1,
                                           "sourceSlot": 2, "triggered": 0, "ManaCost": 73, "ManaCostPayablePool": 46}]},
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
