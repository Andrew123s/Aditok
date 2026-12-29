"""The database functions for the language exchange, called as the app calls them: as `anon`."""

from uuid import uuid4

import psycopg
import pytest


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
    for table in ("exchange", "pair", "message", "apart", "report", "open_reports"):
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


def test_those_are_found_who_speak_each_others_language(ada, ben, person):
    person("Cleo", ["de"], "fr")  # learns something that Ada does not speak
    person("Dan", ["fr"], "en")  # does not speak what Ada learns
    person("Eva", ["de", "fr"], "en", ["food", "music", "call me on 12345"])
    assert ada.find() == ["Eva", "Ben"]  # most in common first
    assert ben.find() == ["Ada"]
    shown = ada("exchange_find")["people"][0]
    assert shown.keys() == {"id", "name", "speaks", "learns", "level", "topics"}
    assert shown["topics"] == ["food", "music"]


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
