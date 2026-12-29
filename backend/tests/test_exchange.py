"""The database functions for the language exchange, called as the app calls them: as `anon`."""

import hashlib
import hmac
import json
import time
from base64 import b64encode, urlsafe_b64decode
from uuid import uuid4

import psycopg
import pytest
from psycopg.types.json import Jsonb


@pytest.fixture
def boss(db):
    """What the person who reads the reports does, in the database itself."""

    def boss(sql, *args):
        db.execute("reset role")
        try:
            return db.execute(sql, args).fetchall()
        finally:
            db.execute("set role anon")

    return boss


class Person:
    def __init__(self, call, name, speaks, learns, topics=(), level="A2"):
        self._call, self.name = call, name
        self.token = call("sync_start", name)["token"]
        self.on = (name, list(speaks), learns, level, list(topics))
        self.id = self("exchange_on", *self.on, True)["me"]["id"]

    def __call__(self, what, *args):
        return self._call(what, self.token, *args)

    def find(self):
        return [p["name"] for p in self("exchange_find")["people"]]

    def chats(self):
        return [(c["name"], c["state"], c["unread"]) for c in self("exchange")["chats"]]

    def send(self, other, text, key=None):
        return self("exchange_send", other.id, key or uuid4(), text)

    def say(self, other, sound, key=None, ms=2000):
        return self("exchange_say", other.id, key or uuid4(), ms, b64encode(sound).decode())

    def hear(self, other, message):
        return self("exchange_hear", other.id, message)

    def ring(self, other, video=False, answer=False):
        return self("exchange_call", other.id, video, answer)

    def ringing(self, other):
        return self("exchange_read", other.id, 0)["call"]

    def read(self, other, after=0):
        return self("exchange_read", other.id, after).get("messages")


@pytest.fixture
def person(call):
    return lambda *args, **more: Person(call, *args, **more)


@pytest.fixture
def ada(person):
    return person("Ada", ["en"], "de", ["music", "food"])


@pytest.fixture
def ben(person):
    return person("Ben", ["de"], "en", ["music"])


@pytest.fixture
def chat(ada, ben):
    ada("exchange_ask", ben.id)
    ben("exchange_answer", ada.id, True)
    return ada, ben


def test_only_the_functions_are_open(db):
    for table in (
        "exchange",
        "pair",
        "message",
        "apart",
        "report",
        "open_reports",
        "recording",
        "evidence",
        "welcome",
        "score",
    ):
        with pytest.raises(psycopg.errors.InsufficientPrivilege):
            db.execute(f"select * from aditok.{table}")
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        db.execute("select aditok.decide(1, true)")


def test_only_adults_with_a_name_and_languages_come_in(call):
    token = call("sync_start", "Kim")["token"]

    def on(name="Kim", speaks=("ko",), learns="en", level="A1", adult=True):
        return call("exchange_on", token, name, list(speaks), learns, level, [], adult).get("error")

    assert on(adult=False) == on(adult=None) == "adults_only"
    assert on(name="  ") == "bad_name"
    assert on(speaks=["en"]) == on(speaks=[]) == on(speaks=["xx"]) == "bad_languages"
    assert on(learns="xx") == on(level="Z9") == "bad_languages"
    assert call("exchange", token)["me"] is None
    assert call("exchange_find", token)["error"] == "exchange_off"
    assert on() is None


def test_those_are_found_who_speak_what_one_learns(ada, ben, person):
    person("Cleo", ["de"], "fr")  # learns something that Ada does not speak, so she comes last
    person("Dan", ["fr"], "en")  # does not speak what Ada learns
    person("Eva", ["de", "fr"], "en", ["food", "music", "call me on 12345"])
    assert ada.find() == ["Eva", "Ben", "Cleo"]  # most in common first
    assert ben.find() == ["Ada"]
    first, *_, last = ada("exchange_find")["people"]
    assert first.keys() == {
        "id", "name", "speaks", "goals", "learns", "level", "topics", "mutual"
    }  # fmt: skip
    assert first["topics"] == ["food", "music"]
    assert (first["mutual"], last["mutual"]) == (True, False)


def test_a_person_learns_several_languages(ada, person):
    def join(goals, speaks=("en",), learns="de"):
        reply = ada("exchange_join", "Ada", list(speaks), Jsonb(goals), learns, [], True)
        return reply.get("error") or reply["me"]

    cleo, dan = person("Cleo", ["fr"], "es"), person("Dan", ["de"], "en")
    me = join({"de": "B1", "fr": "A1"}, ["en", "fr"])
    assert (me["goals"], me["speaks"]) == ({"de": "B1", "fr": "A1"}, ["en"])
    assert (me["learns"], me["level"]) == ("de", "B1")  # for older apps
    assert ada.find() == ["Dan", "Cleo"]
    assert [p["name"] for p in ada("exchange_find", "fr")["people"]] == ["Cleo"]
    assert ada("exchange_ask", cleo.id)["chats"][0]["state"] == "asked"
    assert cleo("exchange_ask", dan.id)["error"] == "partner_gone"
    assert join({"fr": "A1"})["learns"] == "fr"
    for wrong in ({}, [], None, {"xx": "A1"}, {"de": "Z9"}, {"de": None}, {"en": "A1"}):
        assert join(wrong) == "bad_languages"


def test_a_code_brings_two_friends_together(ada, ben, person, boss):
    cleo = person("Cleo", ["en"], "de")  # learns the same as Ada
    codes = [i["code"] for i in ada("exchange_invites", True, None)["invites"]]
    assert len(codes) == 1 and len(codes[0]) == 8
    assert ada("exchange_enter", codes[0])["error"] == "own_code"
    assert cleo("exchange_enter", "nonsense")["error"] == "wrong_code"
    met = cleo("exchange_enter", f" {codes[0][:4]}-{codes[0][4:].lower()} ")
    assert (met["met"], cleo.chats()) == (ada.id, [("Ada", "partner", 0)])
    assert ada.send(cleo, "Hi") == {}
    assert ada("exchange_invites", False, None)["invites"] == []
    assert ben("exchange_enter", codes[0])["error"] == "wrong_code"  # it works once

    code = ada("exchange_invites", True, None)["invites"][0]["code"]
    assert ada("exchange_invites", False, code)["invites"] == []
    assert ben("exchange_enter", code)["error"] == "wrong_code"
    code = ada("exchange_invites", True, None)["invites"][0]["code"]
    boss("update aditok.welcome set until = now() - interval '1 minute' returning 1")
    assert ben("exchange_enter", code)["error"] == "wrong_code"

    # A question that waits becomes a yes. After an end, a code does not bring anybody back.
    ben("exchange_ask", ada.id)
    code = ada("exchange_invites", True, None)["invites"][0]["code"]
    assert ben("exchange_enter", code)["chats"][0]["state"] == "partner"
    ada("exchange_answer", ben.id, False)
    code = ada("exchange_invites", True, None)["invites"][0]["code"]
    assert ben("exchange_enter", code)["error"] == "partner_gone"
    for _ in range(9):
        ada("exchange_invites", True, None)
    assert ada("exchange_invites", True, None)["error"] == "too_many_invites"


def test_a_code_needs_both_in_the_exchange(call, ada):
    code = ada("exchange_invites", True, None)["invites"][0]["code"]
    token = call("sync_start", "New")["token"]
    assert call("exchange_enter", token, code)["error"] == "exchange_off"
    assert call("exchange_invites", token, True, None)["error"] == "exchange_off"
    ada("exchange_off")
    call("exchange_on", token, "New", ["de"], "en", "A1", [], True)
    assert call("exchange_enter", token, code)["error"] == "wrong_code"


def test_nobody_can_write_before_a_yes(ada, ben):
    assert ada.send(ben, "Hi")["error"] == "partner_gone"
    ada("exchange_ask", ben.id)
    assert (ada.chats(), ben.chats()) == ([("Ben", "asked", 0)], [("Ada", "asks", 0)])
    assert ada.find() == ben.find() == []
    assert ada.send(ben, "Hi")["error"] == ben.send(ada, "Hi")["error"] == "partner_gone"
    assert ada("exchange_answer", ben.id, True)["error"] == "partner_gone"  # not to oneself
    ben("exchange_answer", ada.id, True)
    assert ada.send(ben, "Hi") == {}
    assert ben.chats() == [("Ada", "partner", 1)]


def test_two_who_ask_each_other_have_said_yes(ada, ben):
    ada("exchange_ask", ben.id)
    ben("exchange_ask", ada.id)
    assert ada.chats() == [("Ben", "partner", 0)]


def test_a_question_can_be_taken_back(ada, ben):
    ada("exchange_ask", ben.id)
    ada("exchange_answer", ben.id, False)
    assert ben.chats() == []
    assert ada.find() == ["Ben"]


def test_messages_arrive_once_and_in_order(chat):
    ada, ben = chat
    key = uuid4()
    for _ in range(2):  # sent again, because the first answer got lost
        ada.send(ben, " Hallo Ben! ", key)
    ben.send(ada, "Hi Ada!")
    got = ben.read(ada)
    assert [(m["mine"], m["text"]) for m in got] == [(False, "Hallo Ben!"), (True, "Hi Ada!")]
    assert ben.chats() == [("Ada", "partner", 0)]
    assert ada.chats() == [("Ben", "partner", 1)]
    ada.send(ben, "Wie geht's?")
    assert [m["text"] for m in ben.read(ada, got[-1]["id"])] == ["Wie geht's?"]
    assert ada.send(ben, "x" * 1001)["error"] == ada.send(ben, " ")["error"] == "message_too_long"


def test_nobody_else_can_read_a_chat(chat, person):
    ada, ben = chat
    ada.send(ben, "Hallo")
    eva = person("Eva", ["de"], "en")
    assert eva("exchange_read", ada.id, 0)["error"] == "partner_gone"
    assert ada("exchange_read", eva.id, 0)["error"] == "partner_gone"


def test_blocking_ends_it_for_both_and_for_good(chat, boss):
    ada, ben = chat
    ada.send(ben, "Hallo")
    ada("exchange_answer", ben.id, False)
    assert ada.chats() == ben.chats() == ada.find() == ben.find() == []
    assert ben.send(ada, "Why?")["error"] == ben("exchange_ask", ada.id)["error"] == "partner_gone"
    # Nor after leaving and coming back.
    ben("exchange_off")
    ben("exchange_on", *ben.on, True)
    assert ben.find() == ada.find() == []
    assert boss("select count(*) from aditok.message") == [(0,)]


def test_a_report_keeps_the_messages_and_ends_the_chat(chat, boss):
    ada, ben = chat
    ben.send(ada, "Send me money")
    ada.send(ben, "No")
    ada("exchange_report", ben.id, "money", "He asked for money.")
    assert ada.chats() == ben.chats() == ada.find() == []
    [(number, person, reason, messages)] = boss(
        "select id, person, reason, messages from aditok.open_reports"
    )
    assert (person, reason) == ("Ben", "money")
    assert messages == "reported: Send me money\nreporter: No"
    boss("select aditok.decide(%s, true)", number)
    assert boss("select * from aditok.open_reports") == []
    assert ben("exchange")["stopped"] is True
    assert ben("exchange_on", *ben.on, True)["error"] == "exchange_stopped"


def test_three_reports_stop_a_person_until_somebody_has_read_them(ben, person, boss):
    people = [person(name, ["en"], "de") for name in ("Ada", "Cem", "Dana", "Eli")]
    for n, one in enumerate(people[:3]):
        assert ben("exchange")["stopped"] is False, n
        one("exchange_report", ben.id, "insults", "")
        one("exchange_report", ben.id, "insults", "")
    assert ben("exchange")["stopped"] is True
    assert people[3].find() == []
    assert ben("exchange_ask", people[3].id)["error"] == "exchange_stopped"
    boss("select aditok.decide(id, false) from aditok.open_reports")
    assert people[3].find() == ["Ben"]


def test_whoever_is_stopped_can_still_leave(ben, boss):
    boss("update aditok.account set barred = true returning id")
    assert ben("exchange_off")["me"] is None
    assert ben("sync_leave", True) == {}


def test_deleting_the_account_deletes_the_messages(chat, boss):
    ada, ben = chat
    ada.send(ben, "Hallo")
    ben.send(ada, "Hi")
    ben("exchange_report", ada.id, "other", "")
    ada("sync_leave", True)
    assert boss("select count(*) from aditok.message") == [(0,)]
    assert boss("select about, about_name from aditok.report") == [(None, "Ada")]


def test_there_are_limits(ada, person):
    others = [person(f"P{n}", ["de"], "en") for n in range(9)]
    for one in others:
        assert "error" not in ada("exchange_ask", one.id)
    assert "error" not in ada("exchange_ask", others[0].id)
    assert ada("exchange_ask", others[0].id)["error"] == "too_many_tries"


def test_old_messages_go(chat, boss, call):
    ada, ben = chat
    ada.send(ben, "Old")
    boss("update aditok.message set at = now() - interval '91 days' returning id")
    ada.send(ben, "New")
    assert call("awake") is True
    assert [m["text"] for m in ben.read(ada)] == ["New"]


def wav(size=400, mark=b"\0"):
    """As much as the database looks at: the beginning of a WAV file with four bits a sample."""
    return (b"RIFF\0\0\0\0WAVEfmt \x14\0\0\0\x11\0" + mark * size)[:size]


def test_partners_hear_each_other(chat, person):
    ada, ben = chat
    key = uuid4()
    assert ada.say(ben, wav(), key) == ada.say(ben, wav(), key) == {}
    [message] = ben.read(ada)
    assert (message["text"], message["ms"], message["mine"]) == ("Voice message", 2000, False)
    sound = b64encode(wav()).decode()
    assert ben.hear(ada, message["id"]) == ada.hear(ben, message["id"]) == {"sound": sound}
    ada.send(ben, "Hallo")
    assert ben.read(ada)[1]["ms"] is None
    # Nobody else, also not with the number of the message.
    cem = person("Cem", ["en"], "de")
    assert cem.hear(ada, message["id"])["error"] == "partner_gone"
    cem("exchange_ask", ben.id)
    assert cem.say(ben, wav())["error"] == "partner_gone"
    ben("exchange_answer", cem.id, True)
    assert cem.hear(ben, message["id"])["error"] == "recording_gone"


def test_only_recordings_of_the_app_are_taken(chat):
    ada, ben = chat
    assert ada.say(ben, b"MZ" + bytes(400))["error"] == "bad_recording"
    assert ada("exchange_say", ben.id, uuid4(), 2000, "?" * 400)["error"] == "bad_recording"
    assert ada.say(ben, b"")["error"] == "recording_too_long"
    assert ada.say(ben, wav(600_000))["error"] == "recording_too_long"
    assert ada.say(ben, wav(), ms=70_000)["error"] == "recording_too_long"
    assert ben.read(ada) == []


def test_recordings_make_room(chat, boss, call):
    ada, ben = chat
    for _ in range(21):
        assert ada.say(ben, wav(490_000)) == {}
    ben.say(ada, wav())
    first, *_, last, bens = [m["id"] for m in ben.read(ada)]
    assert ben.hear(ada, first)["error"] == "recording_gone"
    assert "sound" in ben.hear(ada, last)
    boss("update aditok.recording set at = now() - interval '31 days' returning message")
    call("awake")
    assert ada.hear(ben, bens)["error"] == "recording_gone"
    assert len(ben.read(ada)) == 22


def test_a_report_keeps_what_the_reported_person_said(chat, boss):
    ada, ben = chat
    ada.say(ben, wav(mark=b"a"))
    ben.say(ada, wav(mark=b"b"))
    [_, message] = ada.read(ben)
    ada("exchange_report", ben.id, "insults", "")
    assert boss("select count(*) from aditok.recording") == [(0,)]
    [(kept, sound)] = boss("select message, sound from aditok.evidence")
    assert (kept, bytes(sound)) == (message["id"], wav(mark=b"b"))
    [(text,)] = boss("select messages from aditok.open_reports")
    assert text.endswith(f"reported: Voice message {kept}")
    ben("sync_leave", True)
    assert boss("select count(*) from aditok.evidence") == [(1,)]


SECRET = "a-secret-that-is-not-real-0123456789-abcdef"


@pytest.fixture
def livekit(boss):
    boss(
        "insert into vault.decrypted_secrets values ('livekit_url', 'wss://x.livekit.cloud '),"
        " ('livekit_key', 'APIkey'), ('livekit_secret', %s) returning name",
        SECRET,
    )


def opened(ticket):
    """What LiveKit reads in a ticket, if the signature is right."""

    def plain(part):
        return urlsafe_b64decode(part + "=" * (-len(part) % 4))

    head, body, mark = ticket.split(".")
    right = hmac.new(SECRET.encode(), f"{head}.{body}".encode(), hashlib.sha256).digest()
    assert plain(mark) == right
    assert json.loads(plain(head)) == {"alg": "HS256", "typ": "JWT"}
    return json.loads(plain(body))


def test_without_a_key_there_are_no_calls(chat):
    ada, ben = chat
    assert ada("exchange_read", ben.id, 0)["calls"] is False
    assert ada.ring(ben)["error"] == "calls_off"


def test_partners_meet_in_one_room(chat, livekit):
    ada, ben = chat
    assert ada("exchange_read", ben.id, 0)["calls"] is True
    assert ada.ringing(ben) is None
    ring = ada.ring(ben, video=True)
    assert ring["url"] == "wss://x.livekit.cloud"
    assert ada.ringing(ben) == {"mine": True, "video": True, "answered": False}
    assert ben.ringing(ada) == {"mine": False, "video": True, "answered": False}
    hers, his = opened(ring["ticket"]), opened(ben.ring(ada, answer=True)["ticket"])
    assert ada.ringing(ben)["answered"] is True
    assert hers["video"] == his["video"]
    assert (hers["sub"], his["sub"], hers["iss"]) == (str(ada.id), str(ben.id), "APIkey")
    assert 60 < hers["exp"] - time.time() <= 121
    grant = hers["video"]
    assert grant["roomJoin"] is True and grant["canPublishData"] is False
    assert grant["canPublishSources"] == ["camera", "microphone"]
    assert hers["roomConfig"]["maxParticipants"] == 2
    # The partner sees it later too. The next call has another room.
    assert [m["text"] for m in ben.read(ada)] == ["Video call"]
    assert ben("exchange_hang_up", ada.id) == {}
    assert ada.ringing(ben) is None
    assert ada.ring(ben, answer=True)["error"] == "call_over"
    assert opened(ben.ring(ada)["ticket"])["video"]["room"] != grant["room"]
    # Calling somebody who is calling takes the call.
    assert ada.ring(ben)["ticket"]
    assert ada.ringing(ben) == {"mine": False, "video": False, "answered": True}


def test_only_partners_can_call(ada, ben, person, livekit):
    assert ada.ring(ben)["error"] == "partner_gone"
    ada("exchange_ask", ben.id)
    assert ada.ring(ben)["error"] == ben.ring(ada)["error"] == "partner_gone"
    ben("exchange_answer", ada.id, True)
    ada.ring(ben)
    cem = person("Cem", ["en"], "de")
    assert cem.ring(ben, answer=True)["error"] == "partner_gone"
    cem("exchange_hang_up", ben.id)
    assert ben.ringing(ada) is not None
    ben("exchange_answer", ada.id, False)
    assert ada.ring(ben)["error"] == "partner_gone"


def test_whoever_is_stopped_cannot_call_or_be_called(chat, livekit, boss):
    ada, ben = chat
    boss("update aditok.account set barred = true where id = %s returning id", ben.id)
    assert ben.ring(ada)["error"] == "exchange_stopped"
    assert ada.ring(ben)["error"] == "partner_gone"


def test_a_call_does_not_ring_or_last_for_ever(chat, livekit, boss, call):
    ada, ben = chat
    ada.ring(ben)
    boss("update aditok.call set at = at - interval '2 minutes' returning id")
    assert ben.ringing(ada) is None
    assert ben.ring(ada, answer=True)["error"] == "call_over"
    ada.ring(ben)
    ben.ring(ada, answer=True)
    boss(
        "update aditok.call set at = at - interval '20 minutes' where ended_at is null returning 1"
    )
    assert ben.ringing(ada)["answered"] is True
    boss("update aditok.call set answered_at = now() - interval '36 minutes' returning id")
    assert ben.ringing(ada) is None
    boss("update aditok.call set at = now() - interval '2 days' returning id")
    call("awake")
    assert boss("select count(*) from aditok.call") == [(0,)]
