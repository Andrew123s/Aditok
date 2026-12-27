import copy
import json
from pathlib import Path

import psycopg
import pytest

from aditok.content import bundle, check, load
from aditok.marking import mark


def activities(course):
    return [a for u in course["units"] for x in u["lessons"] for a in x["activities"]]


def test_the_course_passes_its_checks(course):
    assert check(course) == []


@pytest.mark.parametrize(
    ("change", "said"),
    [
        (lambda a: a["body"]["tiles"].remove("Anna"), "not among the words"),
        (lambda a: a["body"]["gap"].update(missing="t"), "gap does not spell"),
        (lambda a: a["body"].update(hint=""), "hint is missing"),
        (lambda a: a["items"].append("nonsense"), "unknown learning item"),
        (lambda a: a["body"].update(end=""), "end mark"),
        (lambda a: a["body"].update(focus=9), "focus"),
    ],
)
def test_a_broken_exercise_is_reported(course, change, said):
    broken = copy.deepcopy(course)
    change(activities(broken)[0])
    assert any(said in p for p in check(broken))


def test_a_broken_course_is_not_loaded(database, course):
    broken = copy.deepcopy(course)
    broken["name"] = "Broken"
    activities(broken)[0]["body"]["hint"] = ""
    with pytest.raises(ValueError, match="hint is missing"):
        load(database, broken)
    with psycopg.connect(database) as conn:
        assert conn.execute("select name from course").fetchall() == [("German",)]


def test_editing_an_exercise_keeps_the_old_version(database, course):
    edited = copy.deepcopy(course)
    activities(edited)[3]["body"]["praise"] = "Good."
    count = "select count(*), count(*) filter (where status = 'retired') from activity_version"
    with psycopg.connect(database, autocommit=True) as conn:
        load(database, course)
        total, retired = conn.execute(count).fetchone()
        load(database, edited)
        assert conn.execute(count).fetchone() == (total + 1, retired + 1)
        load(database, course)
        assert conn.execute(count).fetchone() == (total + 2, retired + 2)


def test_marking_tells_a_wrong_form_from_a_wrong_order(course):
    body = next(a for a in activities(course) if a["key"] == "bruder")["body"]
    assert mark("build", body, "Ich habe einen Bruder".split()).outcome == "correct"
    assert mark("build", body, "Ich habe ein Bruder".split()).outcome == "form"
    assert mark("build", body, "habe Ich einen Bruder".split()).outcome == "order"
    assert mark("build", body, "Ich habe einen".split()).outcome == "order"
    assert mark("build", body, "Ich ein einen Bruder".split()).outcome == "order"


def test_the_app_carries_the_same_course():
    """After a change: uv run aditok-content ../app/assets/course/de-a1.json"""
    app = Path(__file__).parents[2] / "app" / "assets" / "course" / "de-a1.json"
    assert json.loads(app.read_text(encoding="utf-8")) == bundle()
