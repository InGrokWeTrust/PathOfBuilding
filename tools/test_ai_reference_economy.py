"""Offline tests for documented aggregate economy adapter. No network."""
import copy
import unittest
from unittest.mock import Mock
from urllib.parse import urlsplit,parse_qs

from ai_reference_economy import (Backend, EconomyError, CATEGORIES, HOST,
    leagues,item_rows,currency_rows,snapshot,refresh_delay)


def unique_row(**changes):
    row={"id":1,"name":"Fixture","baseType":"Ring","itemClass":3,"chaosValue":100,
         "corrupted":False,"links":0,"count":5,"listingCount":6}
    row.update(changes)
    return row


class NormalisationTests(unittest.TestCase):
    def test_league_identity(self):
        self.assertEqual(leagues([{"id":"fixture","name":"Fixture"}]),{"fixture":"Fixture"})

    def test_duplicate_league_rejected(self):
        with self.assertRaises(EconomyError):
            leagues([{"id":"x","name":"Fixture"},{"id":"y","name":"Fixture"}])

    def test_item_metadata(self):
        v=item_rows("UniqueAccessory",{"lines":[unique_row()]})[0]
        self.assertEqual((v["corruption"],v["chaos"],v["listingCount"]),(0,100,6))

    def test_missing_corruption_not_guessed(self):
        v=unique_row()
        del v["corrupted"]
        self.assertEqual(item_rows("UniqueAccessory",{"lines":[v]})[0]["corruption"],-1)

    def test_missing_and_invalid_metadata_not_priced(self):
        for changes in ({"count":2},{"listingCount":None},{"chaosValue":float("nan")},
                        {"itemClass":2},{"chaosValue":-1},{"links":7},{"name":"Bad^1"}):
            self.assertEqual(item_rows("UniqueAccessory",{"lines":[unique_row(**changes)]}),[])

    def test_duplicate_item_id_rejected(self):
        with self.assertRaises(EconomyError):
            item_rows("UniqueAccessory",{"lines":[unique_row(),unique_row()]})

    def test_distinct_variants_preserved(self):
        values=item_rows("UniqueAccessory",{"lines":[unique_row(),unique_row(id=2,variant="Alt",chaosValue=250)]})
        self.assertEqual([v["chaos"] for v in values],[100,250])

    def test_currency_estimates_only(self):
        out=currency_rows({"lines":[{"currencyTypeName":"Divine Orb","chaosEquivalent":200},
                                    {"currencyTypeName":"Mirror of Kalandra","chaosEquivalent":50000}]})
        self.assertEqual(out,{"divine":200,"mirror":50000})

    def test_duplicate_currency_rejected(self):
        row={"currencyTypeName":"Divine Orb","chaosEquivalent":200}
        with self.assertRaises(EconomyError):
            currency_rows({"lines":[row,row]})

    def test_snapshot_unverified_realm_patch(self):
        value=snapshot("fixture","Fixture",72000,{c:{"lines":[]} for c in CATEGORIES},{"lines":[]})
        self.assertEqual((value["realm"],value["patch"],value["items"]),("unverified","unverified",[]))
        self.assertNotIn("inputSHA256",value)

    def test_missing_category_rejected(self):
        with self.assertRaises(EconomyError):
            snapshot("fixture","Fixture",72000,{},{"lines":[]})


class BackendTests(unittest.TestCase):
    def setUp(self):
        self.now=72000
        self.mode=200
        self.fetch=Mock(side_effect=self.response)
        self.backend=Backend("Fixture/1.0 (contact: fixture@example.invalid)",
                             backend_enabled=True,fetch=self.fetch,clock=lambda:self.now)

    def response(self,url,agent,etag):
        self.assertTrue(url.startswith(HOST+"/"))
        self.assertIn("contact:",agent)
        if self.mode!=200:
            return self.mode,{"Cache-Control":"max-age=300","ETag":'"fixture"'},None
        p=urlsplit(url)
        if p.path.endswith("/leagues"):
            data=[{"id":"fixture","name":"Fixture"}]
        else:
            q=parse_qs(p.query)
            self.assertEqual(q["league"],["fixture"])
            self.assertIn(q["type"][0],(*CATEGORIES,"Currency"))
            data={"lines":[]}
        return 200,{"Cache-Control":"max-age=300","ETag":'"fixture"'},data

    def collect(self):
        return self.backend.collect("fixture","Fixture")

    def test_backend_requires_explicit_enable_and_contact(self):
        for agent,enabled in (("Fixture/1.0",True),("Fixture/1.0 (contact: fixture@example.invalid)",False)):
            with self.assertRaises(EconomyError):
                Backend(agent,backend_enabled=enabled,fetch=self.fetch)
        self.fetch.assert_not_called()

    def test_five_bounded_public_requests(self):
        self.assertEqual(self.collect()["validatedAt"],self.now)
        self.assertEqual(self.fetch.call_count,5)

    def test_shared_cache_and_etag_revalidation(self):
        self.collect()
        self.now+=899
        self.collect()
        self.assertEqual(self.fetch.call_count,5)
        self.now+=1
        self.mode=304
        self.assertEqual(self.collect()["validatedAt"],self.now)
        self.assertEqual(self.fetch.call_count,10)
        for call in self.fetch.call_args_list[5:]:
            self.assertEqual(call.args[2],'"fixture"')

    def test_longer_source_cache_respected(self):
        self.assertEqual(refresh_delay({"Cache-Control":"public, max-age=3600"}),3600)
        self.assertEqual(refresh_delay({"Cache-Control":"max-age=30"}),900)

    def test_wrong_league_not_queried(self):
        with self.assertRaises(EconomyError):
            self.backend.collect("fixture","Different")
        self.assertEqual(self.fetch.call_count,1)

    def test_rate_limit_blocks_session(self):
        self.mode=429
        for _ in range(2):
            with self.assertRaises(EconomyError):
                self.collect()
        self.assertEqual(self.fetch.call_count,1)

    def test_no_retry_after_unavailable(self):
        self.mode=503
        for _ in range(2):
            with self.assertRaises(EconomyError):
                self.collect()
        self.assertEqual(self.fetch.call_count,1)

    def test_no_arbitrary_endpoint(self):
        with self.assertRaises(EconomyError):
            self.backend._get("/profile")
        self.fetch.assert_not_called()


if __name__=="__main__":
    unittest.main()
