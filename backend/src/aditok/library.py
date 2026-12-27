"""The learner's words: what is due, how well each one is known, and where it came from."""

import json
from datetime import UTC, datetime
from typing import Any
from uuid import UUID

from fsrs import Card, Rating, Scheduler
from psycopg.types.json import Jsonb

from aditok.db import Conn, Row
from aditok.errors import ApiError

SCHEDULER = Scheduler(desired_retention=0.9)
RATINGS = {"again": Rating.Again, "hard": Rating.Hard, "good": Rating.Good, "easy": Rating.Easy}
SHOWN = (
    "c.id, c.german, c.english, c.source, c.due_at, c.reviewed_at, c.stability, c.misses, "
    "c.memory, coalesce(i.detail, '{}') as detail"
)


def _card(row: Row) -> Card:
    return Card.from_json(json.dumps(row["memory"])) if row["memory"] else Card()


def status(row: Row, now: datetime) -> str:
    if not row["reviewed_at"]:
        return "new"
    if row["misses"] >= 2 or SCHEDULER.get_card_retrievability(_card(row), now) < 0.8:
        return "slipping"
    return "strong" if row["stability"] >= 21 else "learning"


def _public(row: Row, now: datetime) -> dict[str, Any]:
    d = row["detail"]
    return {
        "id": row["id"],
        "german": row["german"],
        "english": row["english"],
        "source": row["source"],
        "status": status(row, now),
        "due": row["due_at"] <= now,
        "plural": d.get("plural", ""),
        "picture": d.get("picture", ""),
        "unit": d.get("unit", ""),
    }


def words(conn: Conn, enrolment_id: UUID) -> list[dict[str, Any]]:
    rows = conn.execute(
        f"select {SHOWN} from card c left join learning_item i on i.id = c.item_id "  # noqa: S608
        "where c.enrolment_id = %s order by c.due_at, c.created_at, c.german",
        [enrolment_id],
    )
    now = datetime.now(UTC)
    return [_public(row, now) for row in rows]


def due(conn: Conn, enrolment_id: UUID, limit: int = 20) -> list[dict[str, Any]]:
    """The words most at risk first. Each says when it returns for every answer."""
    rows = conn.execute(
        f"select {SHOWN} from card c left join learning_item i on i.id = c.item_id "  # noqa: S608
        "where c.enrolment_id = %s and c.due_at <= now() "
        "order by c.reviewed_at is null, c.stability, c.created_at, c.german limit %s",
        [enrolment_id, limit],
    )
    now = datetime.now(UTC)
    out = []
    for row in rows:
        returns = {}
        for name, rating in RATINGS.items():
            after, _ = SCHEDULER.review_card(_card(row), rating, now)
            returns[name] = max(1, round((after.due - now).total_seconds() / 60))
        out.append(_public(row, now) | {"returns_in_minutes": returns})
    return out


def review(conn: Conn, card_id: UUID, answer: str) -> dict[str, Any]:
    row = conn.execute(
        f"select {SHOWN} from card c left join learning_item i on i.id = c.item_id "  # noqa: S608
        "where c.id = %s for update of c",
        [card_id],
    ).fetchone()
    if not row:
        raise ApiError(404, "word_not_found", "This word is not in the library.")
    now = datetime.now(UTC)
    after, _ = SCHEDULER.review_card(_card(row), RATINGS[answer], now)
    misses = row["misses"] + 1 if answer == "again" else max(0, row["misses"] - 1)
    conn.execute(
        "update card set memory = %s, stability = %s, misses = %s, due_at = %s, reviewed_at = %s "
        "where id = %s",
        [Jsonb(json.loads(after.to_json())), after.stability, misses, after.due, now, card_id],
    )
    return {"due_at": after.due}


def save(
    conn: Conn, enrolment_id: UUID, german: str, english: str, source: str, item: UUID | None = None
) -> None:
    conn.execute(
        "insert into card (enrolment_id, item_id, german, english, source) "
        "values (%s, %s, %s, %s, %s) on conflict (enrolment_id, german) do nothing",
        [enrolment_id, item, german, english, source],
    )


def remove(conn: Conn, card_id: UUID) -> None:
    conn.execute("delete from card where id = %s", [card_id])


def add_lesson_words(conn: Conn, enrolment_id: UUID, lesson_id: UUID) -> int:
    """A finished lesson puts its new words into the library."""
    return conn.execute(
        "insert into card (enrolment_id, item_id, german, english, source) "
        "select distinct %s::uuid, i.id, i.name, i.detail ->> 'english', 'lesson' "
        "from learning_item i join activity_item x on x.item_id = i.id "
        "join activity a on a.id = x.activity_id "
        "where a.lesson_id = %s and i.kind = 'word' and i.detail ? 'english' "
        "on conflict (enrolment_id, german) do nothing",
        [enrolment_id, lesson_id],
    ).rowcount
