"""The database functions for sync and friends, called as the app calls them: as `anon`."""

import re
from datetime import UTC, date, datetime, timedelta

import psycopg
import pytest
from psycopg.types.json import Jsonb

NOW = datetime.now(UTC) - timedelta(minutes=5)


@pytest.fixture
def turn(call):
    def turn(token, seen=0, *entries):
        return call("sync_turn", token, seen, Jsonb(list(entries)))

    return turn


def entry(key, data=None, kind="card", at=NOW, gone=False):
    return {"kind": kind, "key": key, "data": data or {}, "gone": gone, "at": at.isoformat()}


def log(key, xp, day=None):
    return entry(key, {"xp": xp, "day": str(day or date.today())}, "log")


@pytest.fixture
def pair(call):
    """Two devices of one learner."""
    phone = call("sync_start", "Ada")["token"]
    code = call("sync_invite", phone)["code"]
    return phone, call("sync_join", f" {code[:4].lower()}-{code[4:]} ")["token"]


def test_only_the_functions_are_open(db):
    for table in ("account", "device", "entry", "friendship", "invite", "tries"):
        with pytest.raises(psycopg.errors.InsufficientPrivilege):
            db.execute(f"select * from aditok.{table}")
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        db.execute("select aditok.week(1)")
    assert db.execute("select public.awake()").fetchone()[0] is True


def test_two_devices_share_what_they_do(pair, turn):
    phone, pc = pair
    assert turn(phone, 0, entry("a", {"n": 1}), entry("b", {"n": 2}))["entries"] == []
    got = turn(pc, 0, entry("c", {"n": 3}))
    assert [(e["key"], e["data"]["n"]) for e in got["entries"]] == [("a", 1), ("b", 2)]
    assert (got["seen"], got["devices"], got["more"]) == (3, 2, False)
    assert [e["key"] for e in turn(phone, 2)["entries"]] == ["c"]
    # Nothing comes twice.
    assert turn(pc, 3)["entries"] == [] == turn(phone, 3)["entries"]


def test_the_later_change_wins(pair, turn):
    phone, pc = pair
    turn(phone, 0, entry("a", {"n": 1}))
    # Changed earlier, and without having seen the other one: it loses and is told.
    got = turn(pc, 0, entry("a", {"n": 2}, at=NOW - timedelta(hours=1)))
    assert got["entries"][0]["data"] == {"n": 1}
    # Changed after seeing it, by a clock that is slow: it wins.
    turn(pc, got["seen"], entry("a", {"n": 3}, at=NOW - timedelta(hours=1)))
    got = turn(phone, 1)
    assert got["entries"][0]["data"] == {"n": 3}
    turn(phone, got["seen"], entry("a", gone=True))
    assert turn(pc, 2)["entries"][0]["gone"] is True


def test_a_clock_that_is_ahead_does_not_win_for_ever(pair, turn):
    phone, pc = pair
    turn(phone, 0, entry("a", {"n": 1}, at=NOW + timedelta(days=400)))
    turn(pc, 0, entry("a", {"n": 2}, at=datetime.now(UTC) + timedelta(seconds=30)))
    assert turn(phone, 1)["entries"][0]["data"] == {"n": 2}


def test_a_long_record_comes_in_parts(pair, turn):
    phone, pc = pair
    seen = 0
    for part in range(3):
        seen = turn(phone, seen, *(entry(f"{part}-{i}") for i in range(300)))["seen"]
    keys, seen, more = [], 0, True
    while more:
        got = turn(pc, seen)
        keys += [e["key"] for e in got["entries"]]
        seen, more = got["seen"], got["more"]
    assert len(keys) == len(set(keys)) == 900
    assert turn(pc, seen)["entries"] == []
    assert turn(phone, 0, *(entry(str(i)) for i in range(301))) == {"error": "sync_too_big"}


def test_what_does_not_belong_is_left_out(pair, turn):
    phone, pc = pair
    turn(phone, 0, entry("x", kind="conversation"), entry(""), entry("ok"))
    assert [e["key"] for e in turn(pc)["entries"]] == ["ok"]


def test_codes(call, turn):
    begun = call("sync_start", "Ada")
    assert re.fullmatch("[A-HJ-NP-Z2-9]{20}", begun["recovery"])
    phone = begun["token"]
    first = call("sync_invite", phone)["code"]
    second = call("sync_invite", phone)["code"]
    assert call("sync_join", first) == {"error": "wrong_code"}, "a new code replaces the last"
    assert "token" in call("sync_join", second)
    assert call("sync_join", second) == {"error": "wrong_code"}, "it works once"
    lost = call("sync_join", begun["recovery"])["token"]
    assert turn(lost)["devices"] == 3
    fresh = call("sync_recovery", lost)["recovery"]
    assert call("sync_join", begun["recovery"]) == {"error": "wrong_code"}
    assert "token" in call("sync_join", fresh)
    assert turn("wrong") == {"error": "sync_unknown"} == call("sync_invite", "wrong")


def test_an_old_code_is_over(db, call):
    code = call("sync_invite", call("sync_start", "Ada")["token"])["code"]
    db.execute("reset role")
    db.execute("update aditok.invite set until = now() - interval '1 second'")
    db.execute("set role anon")
    assert call("sync_join", code) == {"error": "wrong_code"}


def test_nobody_can_guess_for_long(call):
    replies = [call("sync_join", "AAAAAAAA") for _ in range(21)]
    assert replies[19] == {"error": "wrong_code"}
    assert replies[20] == {"error": "too_many_tries"}
    begun = [call("sync_start", "x") for _ in range(11)]
    assert "token" in begun[9]
    assert begun[10] == {"error": "too_many_tries"}


def test_leaving(db, pair, call, turn):
    phone, pc = pair
    turn(phone, 0, entry("a"))
    call("sync_leave", pc, False)
    assert turn(pc) == {"error": "sync_unknown"}
    assert turn(phone)["devices"] == 1
    call("sync_leave", phone, True)
    db.execute("reset role")
    left = db.execute(
        "select (select count(*) from aditok.account), (select count(*) from aditok.entry)"
    ).fetchone()
    assert left == (0, 0)


@pytest.fixture
def friends(call):
    """Ada and Ben, who both use friends."""
    found = []
    for name in ("Ada", "Ben"):
        token = call("sync_start", name)["token"]
        found.append((token, call("friends_on", token, name)["code"]))
    return found


def test_friends_see_a_name_and_a_score(call, turn, friends):
    (ada, ada_code), (ben, _) = friends
    today = date.today()
    monday = today - timedelta(days=today.weekday())
    turn(ada, 0, log("1", 10), log("2", 5, monday), log("3", 10, monday - timedelta(days=1)))
    turn(ben, 0, log("1", 25), log("2", 999_999))

    asked = call("friend_add", ben, ada_code)["friends"]
    assert [(f["name"], f["state"], f["week"]) for f in asked] == [("Ada", "asked", None)]
    (ask,) = call("friends", ada)["friends"]
    assert (ask["name"], ask["state"], ask["week"]) == ("Ben", "asks", None), (
        "no score before a yes"
    )
    # Whoever asked cannot say yes.
    assert call("friend_answer", ben, asked[0]["id"], True)["friends"][0]["state"] == "asked"

    seen = call("friend_answer", ada, ask["id"], True)
    assert seen["week"] == 15
    assert set(seen["friends"][0]) == {"id", "name", "state", "week"}
    assert seen["friends"][0]["week"] == 50, "one entry counts 25 at most"
    assert call("friends", ben)["friends"][0]["week"] == 15

    assert call("friend_answer", ben, asked[0]["id"], False)["friends"] == []
    assert call("friends", ada)["friends"] == []


def test_adding_each_other_is_a_yes(call, friends):
    (ada, ada_code), (ben, ben_code) = friends
    call("friend_add", ada, ben_code)
    assert call("friend_add", ben, ada_code)["friends"][0]["state"] == "friend"
    call("friend_add", ada, ben_code)
    assert len(call("friends", ada)["friends"]) == 1
    # Turning friends off takes the learner out of the others' lists, and the code stops working.
    assert call("friends_off", ada)["code"] is None
    assert call("friends", ben)["friends"] == []
    assert call("friend_add", ben, ada_code) == {"error": "wrong_code"}
    assert call("friend_add", ada, ben_code) == {"error": "friends_off"}


def test_wrong_friends(call, friends):
    (ada, ada_code), _ = friends
    assert call("friend_add", ada, ada_code) == {"error": "own_code"}
    assert call("friend_add", ada, "nobody") == {"error": "wrong_code"}
    assert call("friends_on", ada, "  ") == {"error": "bad_name"}
    assert call("friends_on", ada, " Ada L. ")["name"] == "Ada L."
    assert call("friends", "wrong") == {"error": "sync_unknown"}


def test_points_without_sync(call, friends):
    (ada, ada_code), (ben, _) = friends
    monday = date.today() - timedelta(days=date.today().weekday())
    call("friend_add", ben, ada_code)
    assert call("friends_score", ada, monday, 40)["week"] == 40
    call("friend_answer", ada, call("friends", ada)["friends"][0]["id"], True)
    assert call("friends", ben)["friends"][0]["week"] == 40
    assert call("friends_score", ada, monday, 999_999)["week"] == 14000
    assert call("friends_score", ada, monday - timedelta(days=7), 50)["week"] == 0
    # Whoever does not use friends leaves no points here.
    call("friends_off", ada)
    call("friends_score", ada, monday, 30)
    assert call("friends_on", ada, "Ada")["week"] == 0
    assert call("friends_score", "wrong", monday, 1) == {"error": "sync_unknown"}


def test_a_device_that_joins_another_account_leaves_its_own(call, turn):
    old, other, new = (call("sync_start", name) for name in ("Old", "Other", "New"))
    second = call("sync_join", other["recovery"])["token"]
    call("sync_replace", new["token"], old["token"])
    assert call("sync_join", old["recovery"]) == {"error": "wrong_code"}
    call("sync_replace", new["token"], second)  # another device still uses that one
    assert turn(second)["error"] == "sync_unknown"
    assert turn(other["token"])["devices"] == 1
    again = call("sync_join", new["recovery"])["token"]
    call("sync_replace", again, new["token"])
    assert turn(again)["devices"] == 1
