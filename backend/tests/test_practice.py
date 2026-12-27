from datetime import date, timedelta

import pytest

from aditok.corrections import as_said, edits, heard_twice, parts, repairs, sentences
from aditok.course import parse
from aditok.marking import mark
from aditok.progress import streak

DAY = date(2027, 1, 20)


@pytest.mark.parametrize(
    ("before", "after", "changed"),
    [
        ("Ich habe ein Bruder.", "Ich habe einen Bruder.", [("ein", "einen")]),
        ("Ich gehe Schule.", "Ich gehe zur Schule.", [("", "zur ")]),
        ("Ich bin bin müde.", "Ich bin müde.", [("bin", "")]),
        ("Heiße ich Tom", "Ich heiße Tom", None),
        ("Gern spiele ich", "Spiele ich", None),
        ("Ich habe Hunger", "Ich habe Hunger.", []),
        ("Ich muss gehen Hause", "Ich muss nach Hause gehen", None),
    ],
)
def test_a_correction_can_be_drawn(before, after, changed):
    found = parts(before, edits(before, after))
    text = "".join(p["text"] for p in found)
    assert edits(text, after) == set()
    assert "  " not in text
    if changed is not None:
        assert [(p["was"], p["text"]) for p in found if "was" in p] == changed


def test_both_recognisers_must_hear_the_mistake():
    found = parts("Ich habe ein Bruder", {(2, 3, "einen")})
    assert heard_twice(found, "ich habe ein Bruder!")
    assert not heard_twice(found, "Ich habe einen Bruder")


@pytest.mark.parametrize(
    ("repaired", "literal", "said"),
    [
        ("Ich habe einen Bruder.", "ich habe ein Bruder", "Ich habe ein Bruder."),
        ("Er wohnt in Berlin.", "Er wohnen in Berlin", "Er wohnen in Berlin."),
        ("Ich trinke gern den Tee.", "Ich trinke gern der Tee", "Ich trinke gern der Tee."),
        ("Ich kaufe das Hose.", "Ich kaufe das Huse", None),  # a mishearing, not a form
        ("Ich habe Hunger.", "Ich hab Hunger", None),  # normal in speech
        ("Ich habe Hunger.", "Ich habe Hunger", None),
        ("Ich habe Hunger.", "Ich habeab Hunger", None),  # not a word
    ],
)
def test_endings_that_the_recogniser_repaired_are_found(repaired, literal, said):
    assert as_said(repaired, literal) == said
    if said:
        assert repairs(parts(said, edits(said, repaired)), repaired)


def test_sentences():
    assert sentences("Hallo! Ich bin Tom.\n\nUnd du ?") == ["Hallo!", "Ich bin Tom.", "Und du ?"]


TYPED = {"answer": ["Er schläft gern."], "praise": "Right.", "hint": "Look at er.", "focus": 1}


@pytest.mark.parametrize(
    ("typed", "outcome", "says"),
    [
        ("Er schläft gern.", "correct", "Right."),
        ("er schlaeft gern", "correct", "It is written: Er schläft gern."),
        ("Er schlaft gern", "form", "Look at er."),
        ("Er schläft gerne", "wrong", "word 3"),
        ("Gern er schläft", "order", "Start with Er"),
        ("Er", "wrong", "3 words"),
    ],
)
def test_typed_answers(typed, outcome, says):
    result = mark("type", TYPED, [typed])
    assert result.outcome == outcome
    assert says in result.message


@pytest.mark.parametrize(
    ("ago", "expected"),
    [([0, 1, 2], 3), ([1, 2], 2), ([0, 2, 4], 3), ([0, 4], 1), ([5], 0), ([], 0)],
)
def test_two_rest_days_keep_the_streak(ago, expected):
    assert streak({DAY - timedelta(days=n) for n in ago}, DAY) == expected


def test_a_mistake_in_the_course_file_names_its_line():
    with pytest.raises(ValueError, match="line 2"):
        parse("unit a | A | B\nnonsense x")


def test_words_come_back_when_they_are_due(learner):
    body = {"course_id": learner.course, "german": "der Baum", "english": "tree", "source": "own"}
    for _ in range(2):  # saving twice keeps one
        assert learner.call("POST", "/words", json=body).status_code == 201
    course = f"?course_id={learner.course}"
    (word,) = learner.call("GET", f"/words/due{course}").json()
    wait = word["returns_in_minutes"]
    assert wait["again"] < wait["good"] < wait["easy"]
    learner.call("POST", f"/words/{word['id']}/review", json={"answer": "easy"})
    assert learner.call("GET", f"/words/due{course}").json() == []
    assert learner.call("GET", f"/words{course}").json()[0]["status"] in ("learning", "strong")


def test_practice_offers_the_weak_point_and_hides_answers(learner):
    first = next(a for a in learner.lesson()["activities"] if a["kind"] == "choose")
    learner.answer(first, ["no such word"])
    found = learner.call("GET", f"/practice?course_id={learner.course}&skill=grammar").json()
    assert first["id"] in [a["id"] for a in found["activities"]]
    heard = learner.call("GET", f"/practice?course_id={learner.course}&skill=listening").json()
    assert heard["activities"]
    for a in heard["activities"]:
        assert a["body"]["sound"]
        assert not {"speech", "answer"} & a["body"].keys()


def test_placement_starts_later_and_keeps_everything_open(learner, course):
    questions = learner.call("GET", f"/placement?course_id={learner.course}").json()["questions"]
    assert len(questions) == 24
    right = {
        a["body"]["before"] + "|" + a["body"]["after"]: a["body"]["answer"][0]
        for unit in course["units"][:3]
        for lesson in unit["lessons"]
        for a in lesson["activities"]
        if a["kind"] == "choose"
    }
    answers = {
        q["version_id"]: right.get(q["body"]["before"] + "|" + q["body"]["after"], "?")
        for q in questions
    }
    body = {"course_id": learner.course, "answers": answers}
    assert learner.call("POST", "/placement", json=body).json()["first_unit"] == 3
    units = learner.map()["units"]
    assert [u["state"] for u in units[:5]] == ["skipped"] * 3 + ["current", "open"]
    assert learner.home()["next_lesson"]["title"] == units[3]["lessons"][0]["title"]


def test_the_second_mistake_shows_the_answer(learner):
    exercise = learner.lesson(2)["activities"][0]
    wrong = ["Ich", "habe", "ein", "Bruder"]
    first = learner.answer(exercise, wrong).json()["results"][0]
    second = learner.answer(exercise, wrong, help_used=True).json()["results"][0]
    assert "solution" not in first
    assert second["solution"] == "Ich habe einen Bruder."
