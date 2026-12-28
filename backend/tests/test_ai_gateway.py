import json
import time

import httpx
import psycopg
import pytest

from aditok.ai_gateway import AiUnavailable, BudgetReached, Gateway
from aditok.config import ProviderConfig
from aditok.db import open_pool

SCHEMA = {"type": "object", "properties": {"ok": {"type": "boolean"}}, "required": ["ok"]}
ASK = [{"role": "user", "content": "A private sentence"}]


def provider(name):
    return ProviderConfig(
        name=name,
        base_url=f"https://{name}.example/v1",
        api_key=f"key-{name}",
        model="open-model",
        price_in=1,
        price_out=2,
    )


def answer(text, tokens=(100, 50)):
    return httpx.Response(
        200,
        json={
            "choices": [{"message": {"content": text}}],
            "usage": {"prompt_tokens": tokens[0], "completion_tokens": tokens[1]},
        },
    )


@pytest.fixture
def make(database):
    pool = open_pool(database)
    with psycopg.connect(database, autocommit=True) as conn:
        conn.execute("truncate ai_call")

    def build(replies, budget=None):
        calls = []

        def handle(request):
            name = request.url.host.split(".")[0]
            assert request.headers["authorization"] == f"Bearer key-{name}"
            calls.append(name)
            reply = replies[name]
            if isinstance(reply, Exception):
                raise reply
            return reply

        http = httpx.Client(transport=httpx.MockTransport(handle))
        return Gateway([provider(n) for n in replies], pool, http, budget), calls

    yield build
    pool.close()


def log(database):
    with psycopg.connect(database) as conn:
        return conn.execute(
            "select provider, outcome, cost_usd::float from ai_call order by id"
        ).fetchall()


def test_cost_is_recorded_without_content(make, database):
    gateway, _ = make({"first": answer("Hallo")})
    assert gateway.chat("tutor", "v1", ASK).text == "Hallo"
    assert log(database) == [("first", "ok", 0.0002)]
    with psycopg.connect(database) as conn:
        assert "private" not in str(conn.execute("select * from ai_call").fetchall())


@pytest.mark.parametrize(
    ("failure", "outcome"),
    [
        (httpx.Response(500), "error"),
        (httpx.ReadTimeout("slow"), "timeout"),
        (httpx.Response(200, json={"choices": []}), "bad_output"),
        (httpx.Response(200, json=[]), "bad_output"),
    ],
)
def test_the_second_provider_takes_over(make, database, failure, outcome):
    gateway, _ = make({"first": failure, "second": answer("Hallo")})
    assert gateway.chat("tutor", "v1", ASK).provider == "second"
    assert [row[:2] for row in log(database)] == [("first", outcome), ("second", "ok")]


def test_structured_answers_are_checked(make, database):
    gateway, _ = make(
        {"first": answer('{"ok": "yes"}'), "second": answer(json.dumps({"ok": True}))}
    )
    assert gateway.chat("check", "v1", ASK, schema=SCHEMA).data == {"ok": True}
    # A useless answer was still paid for.
    assert log(database)[0] == ("first", "bad_output", 0.0002)


def test_a_failing_provider_is_rested(make):
    gateway, calls = make({"first": httpx.Response(500), "second": answer("Hallo")})
    for _ in range(5):
        gateway.chat("tutor", "v1", ASK)
    assert calls.count("first") == 3
    assert calls.count("second") == 5


def test_a_provider_at_its_limit_is_left_alone_as_long_as_it_asks(make, database, monkeypatch):
    now = 1000.0
    monkeypatch.setattr("aditok.ai_gateway.time.monotonic", lambda: now)
    limited = httpx.Response(429, headers={"retry-after": "120"})
    gateway, calls = make({"first": limited, "second": answer("Hallo")})
    gateway.chat("tutor", "v1", ASK)
    assert [row[:2] for row in log(database)] == [("first", "limited"), ("second", "ok")]
    now += 119
    gateway.chat("tutor", "v1", ASK)
    assert calls.count("first") == 1
    now += 2
    gateway.chat("tutor", "v1", ASK)
    assert calls.count("first") == 2


def test_nothing_is_sent_once_the_budget_is_reached(make):
    gateway, calls = make({"first": answer("Hallo", (400, 0))}, budget=0.00043)
    gateway.chat("tutor", "v1", ASK, max_tokens=10)
    with pytest.raises(BudgetReached):
        gateway.chat("tutor", "v1", ASK, max_tokens=10)
    assert calls == ["first"]


def test_without_providers_callers_are_told(make):
    gateway, _ = make({})
    with pytest.raises(AiUnavailable):
        gateway.chat("tutor", "v1", ASK)


def test_a_slow_model_gets_company(database):
    def handle(request):
        if request.url.host.startswith("slow"):
            time.sleep(1.5)
            return answer("late")
        return answer("quick")

    pool = open_pool(database)
    http = httpx.Client(transport=httpx.MockTransport(handle))
    gateway = Gateway([provider("slow"), provider("fast")], pool, http)
    started = time.monotonic()
    assert gateway.chat("talk", "v1", ASK, hurry=0.2).provider == "fast"
    assert time.monotonic() - started < 1
    # Without a hurry the first one is still given its time.
    assert gateway.chat("talk", "v1", ASK).provider == "slow"
    gateway.askers.shutdown()
    pool.close()
