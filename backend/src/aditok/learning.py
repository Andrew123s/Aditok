"""Events, mastery, and what to do next. The only writer of learning records."""

from datetime import UTC, datetime
from typing import Any
from uuid import UUID

from psycopg.types.json import Jsonb

from aditok import curriculum, mastery
from aditok.db import Conn, Row
from aditok.errors import ApiError
from aditok.marking import mark, weight


def enrol(conn: Conn, profile_id: UUID, course_id: UUID, goal: str | None, minutes: int) -> Row:
    row = conn.execute(
        "insert into enrolment (profile_id, course_id, goal, daily_minutes) "
        "values (%s, %s, %s, %s) on conflict (profile_id, course_id) "
        "do update set goal = excluded.goal, daily_minutes = excluded.daily_minutes "
        "returning id, course_id, goal, daily_minutes",
        [profile_id, course_id, goal, minutes],
    ).fetchone()
    assert row  # noqa: S101
    return row


def enrolment_for(conn: Conn, course_id: UUID) -> Row:
    row = conn.execute(
        "select id, course_id, goal, daily_minutes from enrolment where course_id = %s", [course_id]
    ).fetchone()
    if not row:
        raise ApiError(409, "not_enrolled", "Join the course first.")
    return row


def submit(
    conn: Conn,
    statuses: list[str],
    attempt_id: UUID,
    version_id: UUID,
    answer: list[str],
    help_used: bool,
    duration_ms: int,
    device_time: datetime,
) -> dict[str, Any]:
    """Marks one answer and records it once, however often it is sent."""
    activity = curriculum.version(conn, version_id, statuses)
    if not activity:
        raise ApiError(404, "activity_not_found", "This exercise is not available.")
    enrolment = enrolment_for(conn, activity["course_id"])
    result = mark(activity["kind"], activity["body"], answer)
    occurred_at = min(device_time, datetime.now(UTC))
    inserted = conn.execute(
        "insert into attempt (id, enrolment_id, activity_version_id, answer, outcome, help_used, "
        "duration_ms, occurred_at) values (%s, %s, %s, %s, %s, %s, %s, %s) "
        "on conflict (id) do nothing returning id",
        [
            attempt_id,
            enrolment["id"],
            version_id,
            Jsonb(answer),
            result.outcome,
            help_used,
            duration_ms,
            occurred_at,
        ],
    ).fetchone()
    if not inserted:
        # Sent before. Answer from the stored attempt; another learner's id is invisible here.
        stored = conn.execute(
            "select answer, activity_version_id from attempt where id = %s", [attempt_id]
        ).fetchone()
        if not stored or stored["activity_version_id"] != version_id or stored["answer"] != answer:
            raise ApiError(409, "attempt_id_used", "This attempt id was already used.")
    else:
        for item_id in activity["item_ids"]:
            conn.execute(
                "insert into learning_event (enrolment_id, item_id, attempt_id, skill, "
                "source_kind, success, weight, occurred_at) "
                "values (%s, %s, %s, %s, %s, %s, %s, %s)",
                [
                    enrolment["id"],
                    item_id,
                    attempt_id,
                    activity["skill"],
                    activity["kind"],
                    result.correct,
                    weight(activity["kind"], help_used),
                    occurred_at,
                ],
            )
            rebuild(conn, enrolment["id"], item_id)
    return {"id": attempt_id, "outcome": result.outcome, "message": result.message}


def rebuild(conn: Conn, enrolment_id: UUID, item_id: UUID) -> None:
    events = conn.execute(
        "select success, weight, source_kind, occurred_at from learning_event "
        "where enrolment_id = %s and item_id = %s",
        [enrolment_id, item_id],
    )
    state = mastery.estimate(mastery.Evidence(**row) for row in events)
    conn.execute(
        "insert into item_state (enrolment_id, item_id, mastery, confidence, status, last_seen_at) "
        "values (%s, %s, %s, %s, %s, %s) on conflict (enrolment_id, item_id) do update set "
        "mastery = excluded.mastery, confidence = excluded.confidence, status = excluded.status, "
        "last_seen_at = excluded.last_seen_at",
        [
            enrolment_id,
            item_id,
            state.mastery,
            state.confidence,
            state.status,
            state.last_seen_at,
        ],
    )


def solved(conn: Conn, enrolment_id: UUID) -> set[UUID]:
    rows = conn.execute(
        "select distinct v.activity_id from attempt t join activity_version v "
        "on v.id = t.activity_version_id where t.enrolment_id = %s and t.outcome = 'correct'",
        [enrolment_id],
    )
    return {row["activity_id"] for row in rows}


def course_map(conn: Conn, course_id: UUID, statuses: list[str]) -> dict[str, Any]:
    """Every unit is open. One is marked as current: the first with a lesson left to finish."""
    done = solved(conn, enrolment_for(conn, course_id)["id"])
    lessons = curriculum.lessons(conn, course_id, statuses)
    current_found = False
    units = []
    for unit in curriculum.units(conn, course_id):
        own = [
            {
                "id": x["id"],
                "title": x["title"],
                "minutes": x["minutes"],
                "done": done.issuperset(x["activity_ids"]),
            }
            for x in lessons
            if x["unit_id"] == unit["id"]
        ]
        if not own:
            continue
        if all(x["done"] for x in own):
            state = "done"
        elif current_found:
            state = "open"
        else:
            state, current_found = "current", True
        units.append({**unit, "state": state, "lessons": own})
    return {"id": course_id, "units": units}


def home(conn: Conn, course_id: UUID, statuses: list[str]) -> dict[str, Any]:
    enrolment = enrolment_for(conn, course_id)
    done = solved(conn, enrolment["id"])
    lessons = curriculum.lessons(conn, course_id, statuses)
    following = next((x for x in lessons if not done.issuperset(x["activity_ids"])), None)
    return {
        "missed": missed_sentence(conn, enrolment["id"], statuses),
        "next_lesson": following
        and {
            "id": following["id"],
            "title": following["title"],
            "minutes": following["minutes"],
            "exercises_left": len(set(following["activity_ids"]) - done),
        },
        "lessons_done": sum(done.issuperset(x["activity_ids"]) for x in lessons),
        "lessons_total": len(lessons),
    }


def missed_sentence(conn: Conn, enrolment_id: UUID, statuses: list[str]) -> dict[str, Any] | None:
    """The latest sentence whose last unaided attempt had a wrong form, with the gap left open.

    Fixing it after reading the hint does not clear it. Getting it right without help does."""
    row = conn.execute(
        """
        with latest as (
          select distinct on (v.activity_id) v.activity_id, t.outcome, t.occurred_at
          from attempt t join activity_version v on v.id = t.activity_version_id
          where t.enrolment_id = %(enrolment)s and not t.help_used
          order by v.activity_id, t.occurred_at desc, t.created_at desc
        )
        select a.id as activity_id, a.lesson_id, l.minutes, v.body -> 'gap' as gap, x.occurred_at,
          (select count(distinct e.attempt_id) from learning_event e
           join activity_item i on i.item_id = e.item_id and i.activity_id = a.id
           join attempt t on t.id = e.attempt_id
           where e.enrolment_id = %(enrolment)s and t.outcome = 'form'
             and e.occurred_at > now() - interval '7 days') as times
        from latest x
        join activity a on a.id = x.activity_id
        join lesson l on l.id = a.lesson_id
        join activity_version v on v.activity_id = a.id and v.status = any(%(statuses)s)
        where x.outcome = 'form' and v.body ? 'gap'
        order by x.occurred_at desc limit 1
        """,
        {"enrolment": enrolment_id, "statuses": statuses},
    ).fetchone()
    if not row:
        return None
    return {
        "activity_id": row["activity_id"],
        "lesson_id": row["lesson_id"],
        "minutes": row["minutes"],
        "before": row["gap"]["before"],
        "after": row["gap"]["after"],
        "times_this_week": row["times"],
        "last_tried_at": row["occurred_at"],
    }
