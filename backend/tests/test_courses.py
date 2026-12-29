"""The sixteen languages: every course is whole, and the app carries what is built from it."""

import json
import re
from pathlib import Path
from typing import Any

import pytest

from aditok.content import check, stable_id
from aditok.courses import LANGUAGES, LEVELS, build, every, german, openings, read_plan, scenes
from aditok.readings import readings

APP = Path(__file__).parents[2] / "app" / "assets" / "course"


def opened(file: str) -> Any:
    """A course file as the app opens it."""
    held = json.loads((APP / file).read_text(encoding="utf-8"))
    return changed(opened(held["like"]), held["change"]) if "like" in held else held


def changed(old: Any, change: Any) -> Any:
    if isinstance(change, list):
        return change[0]
    for key, value in change.items():
        place = int(key) if isinstance(old, list) else key
        old[place] = changed(old[place], value)
    return old


SCRIPTS = {
    "ja": "\u3040-\u30ff\u4e00-\u9fff",
    "ko": "\uac00-\ud7a3",
    "zh": "\u4e00-\u9fff",
    "ar": "\u0600-\u06ff",
    "ru": "\u0400-\u04ff",
    "hi": "\u0900-\u097f",
}


def courses():
    return [pytest.param(*x, id=f"{x[0]}-{x[1] or 'en'}") for x in every()]


def test_every_language_is_taught():
    assert {code for code, _ in every()} == set(LANGUAGES)
    assert len(LANGUAGES) == 16


@pytest.mark.parametrize(("code", "base"), courses())
def test_a_course_is_whole_and_in_the_app(code, base):
    """After a change: uv run aditok-courses ../app/assets/course"""
    course = german() if code == "de" else build(code, base)
    assert check(course) == []
    levels = [unit["cefr"] for unit in course["units"]]
    assert levels == sorted(levels, key=LEVELS.index)
    assert set(levels) == set(LEVELS)
    assert {p["key"] for p in read_plan()} - {"meet"} <= {u["key"] for u in course["units"]} | (
        {p["key"] for p in read_plan() if p["level"] == "A1"} if code == "de" else set()
    )
    for unit in course["units"]:
        kinds = {a["kind"] for lesson in unit["lessons"] for a in lesson["activities"]}
        assert {"choose", "build", "type"} <= kinds, unit["key"]
        if unit["cefr"] != "Pre-A1":
            assert {"listen", "read"} <= kinds, unit["key"]
    packed = opened(f"{course['key']}.json")
    assert packed["id"] == str(stable_id(course["key"]))
    assert [u["title"] for u in packed["units"]] == [u["title"] for u in course["units"]]
    exercises = [a for u in course["units"] for x in u["lessons"] for a in x["activities"]]
    carried = [a for u in packed["units"] for x in u["lessons"] for a in x["activities"]]
    assert [a["body"] for a in carried] == [a["body"] for a in exercises]


@pytest.mark.parametrize("code", SCRIPTS)
def test_a_course_is_written_in_its_own_script(code):
    course = build(code)
    for unit in course["units"]:
        for lesson in unit["lessons"]:
            for a in lesson["activities"]:
                if a["kind"] in ("type", "dictate", "build"):
                    said = "".join(a["body"]["answer"])
                    assert re.search(f"[{SCRIPTS[code]}]", said), said


@pytest.mark.parametrize("code", LANGUAGES)
def test_mara_can_open_every_scene(code):
    base = "de" if code == "en" else None
    assert code == "en" or openings(code)
    for scene in scenes(code, base):
        assert scene["opening"] and scene["meaning"], scene["key"]


@pytest.mark.parametrize(
    ("code", "text", "latin"),
    [
        ("ja", "お母さん は 学校 へ 行きます。", "okāsan wa gakkō e ikimasu."),
        ("ko", "안녕하세요", "annyeonghaseyo"),
        ("zh", "你好", "nǐhǎo"),
        ("hi", "मैं काम करता हूँ।", "main kām kartā hūn."),
        ("ar", "صَباح الخَيْر", "ṣabāḥ alkhayr"),
        ("ar", "مِنْحة دِراسيّة", "minḥa dirāsiyya"),
        ("ar", "شَهادة البَكالوريوس", "shahāda albakālūrīūs"),
        ("ru", "Спасибо", "spasibo"),
    ],
)
def test_other_scripts_can_be_read_in_latin_letters(code, text, latin):
    assert readings(code)(text)["latin"].lower() == latin


def test_every_language_has_practice_exams_from_b1_up():
    parts = {"reading", "listening"}
    for code in LANGUAGES:
        base = "sw" if code == "en" else None
        course = german() if code == "de" else build(code, base)
        assert not check(course), code
        assert [x["cefr"] for x in course["mocks"]] == ["B1", "B2", "C1", "C2"], code
        for exam in course["mocks"]:
            keys = {part["key"] for part in exam["parts"]}
            assert parts <= keys <= parts | {"language"}, code
            for part in exam["parts"]:
                least = 8 if part["key"] == "language" else 9
                assert len(part["activities"]) >= least, (code, exam["cefr"], part["key"])
            # The JLPT is the only one that asks for neither.
            assert bool(exam["tasks"]) == (not exam["name"].startswith("JLPT")), code


def test_the_deeper_english_lessons_have_their_meanings_from_the_other_language():
    course = build("en", "es")
    unit = next(u for u in course["units"] if u["key"] == "housing")
    words = [i["detail"] for i in course["items"] if i["key"].startswith("word-housing-m")]
    assert (words[1]["target"], words[1]["meaning"]) == ("tenant", "el inquilino")
    said = [a["body"] for x in unit["lessons"] for a in x["activities"] if a["kind"] == "read"]
    assert all(body["text"] != body["meaning"] for body in said)
