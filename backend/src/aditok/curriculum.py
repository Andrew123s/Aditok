"""Reads course content. Answers and hints stay on the server."""

from typing import Any
from uuid import UUID

from aditok.db import Conn, Row

HIDDEN = {"answer", "hint", "order_hint", "praise", "focus", "gap", "speech"}


def courses(conn: Conn) -> list[Row]:
    return conn.execute(
        "select id, language_code, name from course order by language_code"
    ).fetchall()


def units(conn: Conn, course_id: UUID) -> list[Row]:
    return conn.execute(
        "select id, cefr, title, example, writing_task, scene_key from unit "
        "where course_id = %s order by position",
        [course_id],
    ).fetchall()


def lessons(conn: Conn, course_id: UUID, statuses: list[str]) -> list[Row]:
    """Lessons in course order, each with the ids of its visible activities."""
    return conn.execute(
        "select l.id, l.unit_id, l.title, l.minutes, "
        "array_agg(a.id order by a.position) as activity_ids "
        "from lesson l join unit u on u.id = l.unit_id join activity a on a.lesson_id = l.id "
        "join activity_version v on v.activity_id = a.id and v.status = any(%s) "
        "where u.course_id = %s group by l.id, u.position order by u.position, l.position",
        [statuses, course_id],
    ).fetchall()


def lesson(conn: Conn, lesson_id: UUID, statuses: list[str]) -> Row | None:
    found = conn.execute(
        "select l.id, l.title, l.minutes, l.intro, u.course_id, u.title as unit_title "
        "from lesson l join unit u on u.id = l.unit_id where l.id = %s",
        [lesson_id],
    ).fetchone()
    if not found:
        return None
    rows = conn.execute(
        "select a.id, v.id as version_id, a.kind, v.body from activity a "
        "join activity_version v on v.activity_id = a.id and v.status = any(%s) "
        "where a.lesson_id = %s order by a.position",
        [statuses, lesson_id],
    )
    found["activities"] = [{**row, "body": public_body(row["body"])} for row in rows]
    return found if found["activities"] else None


def public_body(body: dict[str, Any]) -> dict[str, Any]:
    """What the app may see. For something to hear it learns only that there is a sound."""
    shown = {key: value for key, value in body.items() if key not in HIDDEN}
    return shown | {"sound": True} if "speech" in body else shown


def version(conn: Conn, version_id: UUID, statuses: list[str]) -> Row | None:
    """One activity version with its course and items, for marking. Retired versions still count,
    because an answer may arrive after the content has changed."""
    return conn.execute(
        "select v.id, v.body, a.id as activity_id, a.kind, a.skill, a.lesson_id, u.course_id, "
        "array(select item_id from activity_item i where i.activity_id = a.id) as item_ids "
        "from activity_version v join activity a on a.id = v.activity_id "
        "join lesson l on l.id = a.lesson_id join unit u on u.id = l.unit_id "
        "where v.id = %s and v.status = any(%s)",
        [version_id, [*statuses, "retired"]],
    ).fetchone()
