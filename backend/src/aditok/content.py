"""Checks a course file and loads it. Content that fails a check is never loaded."""

import json
import sys
from typing import Any
from uuid import NAMESPACE_URL, UUID, uuid5

import psycopg
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb

from aditok.config import ROOT, get_settings
from aditok.course import extend

FOLDER = ROOT / "content"
ENDINGS = (".", "?", "!")


def courses() -> list[dict[str, Any]]:
    """Every course, with the text file of the same language joined to it."""
    found = []
    for path in sorted(FOLDER.glob("*.json")):
        course = json.loads(path.read_text(encoding="utf-8"))
        if "units" not in course:
            continue
        for text in sorted(FOLDER.glob(f"{course['language']}-*.txt")):
            course = extend(course, text.read_text(encoding="utf-8"))
        found.append(course)
    return found


def stable_id(*parts: str) -> UUID:
    return uuid5(NAMESPACE_URL, "aditok/" + "/".join(parts))


def check(course: dict[str, Any]) -> list[str]:
    """Returns every problem found, in words an editor can act on."""
    problems: list[str] = []
    seen: set[str] = set()
    items = {item["key"] for item in course["items"]}
    for unit in course["units"]:
        for lesson in unit["lessons"]:
            for a in lesson["activities"]:
                where = f"{unit['key']}/{lesson['key']}/{a['key']}"
                body = a["body"]
                if where in seen:
                    problems.append(f"{where}: this key is used twice")
                seen.add(where)
                for item in a["items"]:
                    if item not in items:
                        problems.append(f"{where}: unknown learning item {item!r}")
                if not a["items"]:
                    problems.append(f"{where}: teaches no learning item")
                for field in ("prompt", "praise", "hint"):
                    if not body.get(field):
                        problems.append(f"{where}: {field} is missing")
                problems += [f"{where}: {p}" for p in check_answer(a["kind"], body)]
    return problems


def check_answer(kind: str, body: dict[str, Any]) -> list[str]:
    answer, problems, whole = body["answer"], [], ""
    if kind == "build":
        left = list(body["tiles"])
        for word in answer:
            if word not in left:
                problems.append(f"the answer needs {word!r}, which is not among the words")
            else:
                left.remove(word)
        if body["tiles"][: len(answer)] == answer:
            problems.append("the words are already in the right order")
        if not body.get("order_hint"):
            problems.append("order_hint is missing")
        if not 0 <= body.get("focus", -1) < len(answer):
            problems.append("focus does not point at a word of the answer")
        end = str(body.get("end", ""))
        if end not in ENDINGS:
            problems.append("the sentence needs an end mark")
        whole = " ".join(answer) + end
    elif kind in ("type", "dictate"):
        whole = answer[0]
        if whole[-1:] not in ENDINGS:
            problems.append("the sentence needs an end mark")
    else:
        if len(answer) != 1 or answer[0] not in body["options"]:
            problems.append("the answer is not one of the options")
        if len(set(body["options"])) != len(body["options"]):
            problems.append("an option appears twice")
        if kind == "choose":
            whole = body["before"] + answer[0] + body["after"]
        elif kind == "read" and not body.get("text"):
            problems.append("the text is missing")
        elif kind == "picture" and not body.get("picture"):
            problems.append("the picture is missing")
    if kind in ("hear", "dictate", "listen") and not body.get("speech"):
        problems.append("there is nothing to hear")
    gap = body.get("gap")
    if gap and gap["before"] + gap["missing"] + gap["after"] != whole:
        problems.append(f"the gap does not spell the answer {whole!r}")
    return problems


def load(url: str, course: dict[str, Any]) -> None:
    problems = check(course)
    if problems:
        raise ValueError("Course not loaded:\n" + "\n".join(problems))
    language = course["language"]
    course_id = stable_id(course["key"])
    with psycopg.connect(url, row_factory=dict_row) as conn:
        for code, name in {language: course["language_name"], "en": "English"}.items():
            conn.execute(
                "insert into language (code, name) values (%s, %s) on conflict do nothing",
                [code, name],
            )
        conn.execute(
            "insert into course (id, language_code, taught_in, name) values (%s, %s, 'en', %s) "
            "on conflict (id) do update set name = excluded.name",
            [course_id, language, course["name"]],
        )
        for item in course["items"]:
            conn.execute(
                "insert into learning_item (id, language_code, kind, name, cefr, detail) "
                "values (%s, %s, %s, %s, %s, %s) on conflict (id) do update set "
                "name = excluded.name, detail = excluded.detail",
                [
                    stable_id(language, "item", item["key"]),
                    language,
                    item["kind"],
                    item["name"],
                    item["cefr"],
                    Jsonb(item.get("detail") or {}),
                ],
            )
        kept: list[UUID] = []
        for u, unit in enumerate(course["units"]):
            unit_id = stable_id(course["key"], unit["key"])
            conn.execute(
                "insert into unit (id, course_id, cefr, position, title, example, "
                "writing_task, scene_key) values (%s, %s, %s, %s, %s, %s, %s, %s) "
                "on conflict (id) do update set position = excluded.position, "
                "title = excluded.title, example = excluded.example, "
                "writing_task = excluded.writing_task, scene_key = excluded.scene_key",
                [
                    unit_id,
                    course_id,
                    unit["cefr"],
                    u,
                    unit["title"],
                    unit["example"],
                    unit.get("writing_task"),
                    unit.get("scene"),
                ],
            )
            for n, lesson in enumerate(unit["lessons"]):
                lesson_id = stable_id(course["key"], unit["key"], lesson["key"])
                conn.execute(
                    "insert into lesson (id, unit_id, position, title, minutes, intro) "
                    "values (%s, %s, %s, %s, %s, %s) on conflict (id) do update set "
                    "position = excluded.position, title = excluded.title, "
                    "minutes = excluded.minutes, intro = excluded.intro",
                    [
                        lesson_id,
                        unit_id,
                        n,
                        lesson["title"],
                        lesson["minutes"],
                        Jsonb(lesson.get("intro") or {}),
                    ],
                )
                for p, a in enumerate(lesson["activities"]):
                    kept.append(load_activity(conn, course, lesson_id, p, a))
        # Removed activities are retired, not deleted, so past answers keep their meaning.
        conn.execute(
            "update activity_version set status = 'retired' where activity_id in (select a.id "
            "from activity a join lesson l on l.id = a.lesson_id join unit u on u.id = l.unit_id "
            "where u.course_id = %s) and not activity_id = any(%s)",
            [course_id, kept],
        )


def load_activity(
    conn: psycopg.Connection[dict[str, Any]],
    course: dict[str, Any],
    lesson_id: UUID,
    position: int,
    a: dict[str, Any],
) -> UUID:
    activity_id = stable_id(str(lesson_id), a["key"])
    conn.execute(
        "insert into activity (id, lesson_id, position, kind, skill) values (%s, %s, %s, %s, %s) "
        "on conflict (id) do update set position = excluded.position",
        [activity_id, lesson_id, position, a["kind"], a["skill"]],
    )
    conn.execute("delete from activity_item where activity_id = %s", [activity_id])
    for item in a["items"]:
        conn.execute(
            "insert into activity_item (activity_id, item_id) values (%s, %s)",
            [activity_id, stable_id(course["language"], "item", item)],
        )
    newest = conn.execute(
        "select version, body, status from activity_version where activity_id = %s "
        "order by version desc limit 1",
        [activity_id],
    ).fetchone()
    if newest and newest["body"] == a["body"] and newest["status"] in ("checked", "published"):
        return activity_id
    conn.execute(
        "update activity_version set status = 'retired' where activity_id = %s", [activity_id]
    )
    number = newest["version"] + 1 if newest else 1
    conn.execute(
        "insert into activity_version (id, activity_id, version, body, status) "
        "values (%s, %s, %s, %s, 'checked')",
        [stable_id(str(activity_id), str(number)), activity_id, number, Jsonb(a["body"])],
    )
    return activity_id


def load_all(url: str) -> list[str]:
    found = courses()
    for course in found:
        load(url, course)
    return [course["key"] for course in found]


def main() -> None:
    try:
        print("Loaded " + ", ".join(load_all(get_settings().database_url)))
    except ValueError as error:
        sys.exit(str(error))


if __name__ == "__main__":
    main()
