from datetime import UTC, datetime, timedelta
from uuid import uuid4

import psycopg
import pytest
from fastapi.testclient import TestClient

from aditok.config import Settings
from aditok.identity import EXPORTED
from aditok.main import create_app

RIGHT = "Ich habe einen Bruder".split()
FORM = "Ich habe ein Bruder".split()


def test_health(client):
    assert client.get("/v1/health").json() == {"status": "ok"}


@pytest.mark.parametrize("header", [{}, {"Authorization": "Bearer nonsense"}])
def test_sign_in_is_needed(client, header):
    reply = client.get("/v1/me", headers=header)
    assert reply.status_code == 401
    assert reply.json()["code"] == "sign_in_required"
    assert reply.json()["request_id"] == reply.headers["X-Request-Id"]


def test_age_must_be_confirmed(client):
    for body in ({"display_name": "Kit"}, {"display_name": "Kit", "age_confirmed": False}):
        assert client.post("/v1/guest", json=body).status_code == 422


def test_profile_and_switches(learner):
    me = learner.call("GET", "/me").json()
    assert (me["display_name"], me["reminders_on"], me["streaks_on"]) == ("Ada", False, True)
    changed = learner.call(
        "PATCH", "/me", json={"streaks_on": False, "time_zone": "Europe/Prague"}
    ).json()
    assert (changed["streaks_on"], changed["time_zone"]) == (False, "Europe/Prague")
    assert learner.call("PATCH", "/me", json={"time_zone": "Mars/Base"}).status_code == 422
    assert learner.call("PATCH", "/me", json={"id": str(uuid4())}).status_code == 422


def test_nothing_is_consented_to_by_default(learner):
    assert not any(learner.call("GET", "/me/consents").json().values())
    for granted in (True, False):
        reply = learner.call(
            "PUT", "/me/consents", json={"purpose": "training", "granted": granted}
        )
        assert reply.json()["training"] is granted
    assert len(learner.call("GET", "/me/export").json()["consent"]) == 2


def test_the_answer_is_not_sent_to_the_app(learner):
    for unit in (0, 1):
        for activity in learner.lesson(unit)["activities"]:
            assert not {"answer", "hint", "order_hint", "praise", "focus", "gap"} & set(
                activity["body"]
            )


def test_a_missed_ending_comes_back_on_home(learner):
    assert learner.home()["missed"] is None
    bruder = learner.lesson(2)["activities"][0]
    reply = learner.answer(bruder, FORM).json()["results"][0]
    assert reply["outcome"] == "form"
    assert "der word" in reply["message"]
    missed = learner.home()["missed"]
    assert (missed["before"], missed["after"]) == ("Ich habe ein", " Bruder.")
    assert missed["times_this_week"] == 1
    assert missed["activity_id"] == bruder["id"]
    learner.answer(bruder, RIGHT, help_used=True)
    assert learner.home()["missed"] is not None
    learner.answer(bruder, RIGHT)
    assert learner.home()["missed"] is None


def test_a_wrong_order_is_not_shown_as_a_missing_ending(learner):
    learner.answer(learner.lesson(2)["activities"][0], RIGHT[::-1])
    assert learner.home()["missed"] is None


def finish(learner, course, unit):
    shown = learner.map()["units"][unit]["lessons"]
    for lesson, source in zip(shown, course["units"][unit]["lessons"], strict=True):
        got = learner.call("GET", f"/lessons/{lesson['id']}").json()
        for activity, original in zip(got["activities"], source["activities"], strict=True):
            result = learner.answer(activity, original["body"]["answer"]).json()["results"][0]
            assert result["outcome"] == "correct", original


def test_every_exercise_accepts_its_answer_and_moves_the_course_on(learner, course):
    for unit in range(len(course["units"])):
        states = [u["state"] for u in learner.map()["units"]]
        assert states[: unit + 1] == ["done"] * unit + ["current"]
        finish(learner, course, unit)
    home = learner.home()
    assert home["next_lesson"] is None
    assert home["lessons_done"] == home["lessons_total"] == 74
    # The new words of finished lessons are in the library, ready to review.
    words = learner.call("GET", f"/words?course_id={learner.course}").json()
    assert len(words) == home["words_due"] == 180
    assert {w["status"] for w in words} == {"new"}


def test_sending_an_attempt_twice_counts_once(learner):
    bruder = learner.lesson(2)["activities"][0]
    same = {"id": str(uuid4())}
    first, second = (learner.answer(bruder, FORM, **same).json() for _ in range(2))
    assert first == second
    assert len(learner.call("GET", "/me/export").json()["attempt"]) == 1
    assert learner.answer(bruder, RIGHT, **same).status_code == 409


def test_offline_answers_are_replayed_in_time_order(learner):
    bruder = learner.lesson(2)["activities"][0]
    now = datetime.now(UTC)
    late, early = (
        {
            "id": str(uuid4()),
            "activity_version_id": bruder["version_id"],
            "answer": words,
            "device_time": (now - timedelta(hours=hours)).isoformat(),
        }
        for words, hours in ((RIGHT, 1), (FORM, 2))
    )
    reply = learner.call("POST", "/attempts", json={"attempts": [late, early]}).json()["results"]
    assert [r["outcome"] for r in reply] == ["correct", "form"]
    assert learner.home()["missed"] is None


def test_a_wrong_device_clock_cannot_write_the_future(learner):
    learner.answer(learner.lesson(2)["activities"][0], RIGHT, device_time="2099-01-01T00:00:00Z")
    stored = learner.call("GET", "/me/export").json()["attempt"][0]["occurred_at"]
    assert datetime.fromisoformat(stored) <= datetime.now(UTC)


def test_joining_comes_first(new_learner):
    outsider = new_learner()
    reply = outsider.call("GET", f"/home?course_id={outsider.course}")
    assert (reply.status_code, reply.json()["code"]) == (409, "not_enrolled")
    assert outsider.call("POST", "/enrolments", json={"course_id": str(uuid4())}).status_code == 404


def test_learners_cannot_reach_each_other(learner, new_learner):
    other = new_learner().join()
    bruder = learner.lesson(2)["activities"][0]
    used = str(uuid4())
    learner.answer(bruder, FORM, id=used)
    assert other.home()["missed"] is None
    assert other.call("GET", "/me/export").json()["attempt"] == []
    assert other.answer(bruder, FORM, id=used).status_code == 409
    other.call("DELETE", "/me")
    assert learner.home()["missed"] is not None


def test_row_rules_hold_even_without_a_where_clause(database, learner):
    learner.answer(learner.lesson(2)["activities"][0], FORM)
    with psycopg.connect(database) as conn:
        conn.execute("set local role aditok_api")
        for table in EXPORTED:
            assert conn.execute(f"select count(*) from {table}").fetchone() == (0,), table


def test_every_table_about_a_learner_has_row_rules_and_is_exported(database):
    with psycopg.connect(database) as conn:
        linked = conn.execute(
            "select distinct table_name from information_schema.columns "
            "where table_schema = 'public' and column_name in ('profile_id', 'enrolment_id')"
        )
        personal = {row[0] for row in linked} | {"profile", "turn"}
        guarded = conn.execute(
            "select relname from pg_class where relrowsecurity "
            "and relnamespace = 'public'::regnamespace"
        )
        assert personal == {row[0] for row in guarded} == set(EXPORTED)


def test_deletion_removes_everything(database, learner):
    learner.answer(learner.lesson(2)["activities"][0], FORM)
    data = learner.call("GET", "/me/export").json()
    empty = {t for t in EXPORTED if not data[t]}
    assert empty == {"consent", "card", "conversation", "turn", "writing", "tutor_memory"} | {
        "content_report"
    }
    profile, enrolment = data["profile"][0]["id"], data["enrolment"][0]["id"]
    assert learner.call("DELETE", "/me").status_code == 204
    assert learner.call("GET", "/me").json()["code"] == "no_profile"
    with psycopg.connect(database) as conn:
        for table in EXPORTED:
            if table == "turn":  # goes with its conversation
                continue
            key = {"profile": "id", "preference": "profile_id", "consent": "profile_id"}
            key["content_report"] = "profile_id"
            key = key.get(table, "id" if table == "enrolment" else "enrolment_id")
            owner = enrolment if key == "enrolment_id" or table == "enrolment" else profile
            found = conn.execute(f"select count(*) from {table} where {key} = %s", [owner])
            assert found.fetchone() == (0,), table


def test_unchecked_content_is_hidden_outside_development(learner, database, monkeypatch):
    monkeypatch.setattr(Settings, "content_statuses", ["published"])
    with TestClient(create_app(Settings(database_url=database, _env_file=None))) as strict:
        reply = strict.get(f"/v1/courses/{learner.course}", headers=learner.headers)
        assert reply.json()["units"] == []


def test_development_sign_in_cannot_reach_production():
    with pytest.raises(ValueError, match="only allowed in the local"):
        Settings(environment="production", _env_file=None)
