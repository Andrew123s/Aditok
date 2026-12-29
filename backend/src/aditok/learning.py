"""Events, mastery, and what to do next. The only writer of learning records."""

from datetime import UTC, date, datetime
from typing import Any
from uuid import UUID

from psycopg.types.json import Jsonb

from aditok import curriculum, library, mastery, progress
from aditok.db import Conn, Row
from aditok.errors import ApiError
from aditok.marking import mark, weight


def enrol(
    conn: Conn,
    profile_id: UUID,
    course_id: UUID,
    goal: str | None,
    minutes: int,
    goal_date: date | None = None,
) -> Row:
    row = conn.execute(
        "insert into enrolment (profile_id, course_id, goal, daily_minutes, goal_date) "
        "values (%s, %s, %s, %s, %s) on conflict (profile_id, course_id) "
        "do update set goal = excluded.goal, daily_minutes = excluded.daily_minutes, "
        "goal_date = excluded.goal_date returning id, course_id, goal, daily_minutes, goal_date",
        [profile_id, course_id, goal, minutes, goal_date],
    ).fetchone()
    assert row  # noqa: S101
    return row


def enrolment_for(conn: Conn, course_id: UUID) -> Row:
    row = conn.execute(
        "select id, course_id, goal, daily_minutes, first_unit, goal_date from enrolment "
        "where course_id = %s",
        [course_id],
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
    kind = activity["kind"]
    result = mark(kind, activity["body"], answer)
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
        known = already_right(conn, enrolment["id"], activity["activity_id"], attempt_id)
        # Repeating something easy earns almost nothing.
        xp = 0 if not result.correct else 1 if known else 5 if help_used else 10
        progress.log(conn, enrolment["id"], "exercise", xp, min(duration_ms // 1000, 180))
        if result.correct and not known and activity["lesson_id"]:
            lesson = curriculum.lesson(conn, activity["lesson_id"], statuses)
            done = solved(conn, enrolment["id"])
            if lesson and done.issuperset(a["id"] for a in lesson["activities"]):
                library.add_lesson_words(conn, enrolment["id"], activity["lesson_id"])
    reply = {"id": attempt_id, "outcome": result.outcome, "message": result.message}
    if help_used and not result.correct:
        body = activity["body"]
        reply["solution"] = " ".join(body["answer"]) + body.get("end", "")
    return reply


def already_right(conn: Conn, enrolment_id: UUID, activity_id: UUID, attempt_id: UUID) -> bool:
    return bool(
        conn.execute(
            "select from attempt t join activity_version v on v.id = t.activity_version_id "
            "where t.enrolment_id = %s and v.activity_id = %s and t.id <> %s "
            "and t.outcome = 'correct' limit 1",
            [enrolment_id, activity_id, attempt_id],
        ).fetchone()
    )


def note(
    conn: Conn, enrolment_id: UUID, item_id: UUID, skill: str, source: str, success: bool, w: float
) -> None:
    """Evidence from free speech or writing."""
    conn.execute(
        "insert into learning_event (enrolment_id, item_id, skill, source_kind, success, weight, "
        "occurred_at) values (%s, %s, %s, %s, %s, %s, now())",
        [enrolment_id, item_id, skill, source, success, w],
    )
    rebuild(conn, enrolment_id, item_id)


def weakest(conn: Conn, enrolment_id: UUID, limit: int = 4) -> list[Row]:
    """What went wrong lately and is not firm yet."""
    return conn.execute(
        "select i.id, i.name, i.kind, s.mastery from item_state s "
        "join learning_item i on i.id = s.item_id where s.enrolment_id = %s and s.mastery < 0.6 "
        "and exists (select from learning_event e where e.enrolment_id = s.enrolment_id "
        "and e.item_id = s.item_id and not e.success) order by s.mastery, i.name limit %s",
        [enrolment_id, limit],
    ).fetchall()


SKILL_KINDS = {
    "listening": ["listen", "dictate", "hear"],
    "reading": ["read"],
    "grammar": ["choose", "build"],
    "writing": ["type"],
    "pictures": ["picture"],
}


def practice(conn: Conn, course_id: UUID, statuses: list[str], skill: str) -> dict[str, Any]:
    """Eight exercises for one skill: weak points first, then what was not seen for longest."""
    enrolment = enrolment_for(conn, course_id)
    done = solved(conn, enrolment["id"])
    reached = {
        u["id"] for u in course_map(conn, course_id, statuses)["units"] if u["state"] != "open"
    }
    kinds = [k for each in SKILL_KINDS.values() for k in each]
    rows = conn.execute(
        "select a.id, v.id as version_id, a.kind, v.body, l.unit_id, "
        "coalesce((select min(s.mastery) from activity_item x join item_state s "
        "  on s.item_id = x.item_id and s.enrolment_id = %(e)s where x.activity_id = a.id), 1) "
        "  as mastery, "
        "(select max(t.occurred_at) from attempt t join activity_version w "
        "  on w.id = t.activity_version_id where w.activity_id = a.id "
        "  and t.enrolment_id = %(e)s) as seen "
        "from activity a join lesson l on l.id = a.lesson_id join unit u on u.id = l.unit_id "
        "join activity_version v on v.activity_id = a.id and v.status = any(%(st)s) "
        "where u.course_id = %(c)s and a.kind = any(%(k)s)",
        {
            "e": enrolment["id"],
            "st": statuses,
            "c": course_id,
            "k": SKILL_KINDS.get(skill, kinds),
        },
    ).fetchall()
    rows = [r for r in rows if r["unit_id"] in reached]
    never = datetime.min.replace(tzinfo=UTC)
    rows.sort(key=lambda r: (r["seen"] is None, r["mastery"], r["seen"] or never, str(r["id"])))
    # Questions about one text stay together, so it is read or heard once.
    chosen = sorted(rows[:8], key=lambda r: (r["body"].get("title") or "", r["kind"]))
    return {
        "title": skill.capitalize(),
        "unit_title": "Practice",
        "minutes": 5,
        "intro": {},
        "activities": [
            {
                "id": r["id"],
                "version_id": r["version_id"],
                "kind": r["kind"],
                "body": curriculum.public_body(r["body"]),
                "done": False,
                "solved": r["id"] in done,
            }
            for r in chosen
        ],
    }


def placement(conn: Conn, course_id: UUID, statuses: list[str]) -> dict[str, Any]:
    """Two questions for each unit, from easy to hard."""
    rows = conn.execute(
        "select * from (select a.id, v.id as version_id, a.kind, v.body, u.position as unit, "
        "a.position, row_number() over (partition by u.id order by a.position desc, a.id) as n "
        "from activity a join lesson l on l.id = a.lesson_id join unit u on u.id = l.unit_id "
        "join activity_version v on v.activity_id = a.id and v.status = any(%s) "
        "where u.course_id = %s and a.kind = 'choose' and a.skill = 'grammar' "
        "and jsonb_array_length(v.body -> 'options') = 3) q where n <= 2 "
        "order by unit, position, id",
        [statuses, course_id],
    )
    return {
        "questions": [
            {"unit": r["unit"], "version_id": r["version_id"], "id": r["id"], "kind": r["kind"]}
            | {"done": False, "body": curriculum.public_body(r["body"])}
            for r in rows
        ]
    }


def place(
    conn: Conn, course_id: UUID, statuses: list[str], answers: dict[UUID, str]
) -> dict[str, Any]:
    """Starts at the first unit that was not fully right, or after the hardest one that was.

    Units without an answer were not asked about. Every unit stays open.
    """
    enrolment = enrolment_for(conn, course_id)
    units = curriculum.units(conn, course_id)
    asked = _asked(conn, course_id, statuses, answers)
    missed = [unit for unit, right in asked.items() if not right]
    first = enrolment["first_unit"]
    if missed:
        first = min(missed)
    elif asked:
        first = min(max(asked) + 1, len(units) - 1)
    conn.execute("update enrolment set first_unit = %s where id = %s", [first, enrolment["id"]])
    return {"first_unit": first, "title": units[first]["title"]}


def all_right(
    conn: Conn, course_id: UUID, statuses: list[str], answers: dict[UUID, str]
) -> dict[str, bool]:
    """Whether these answers are right, so that the test can go on with harder or easier units."""
    asked = _asked(conn, course_id, statuses, answers)
    return {"right": bool(asked) and all(asked.values())}


def _asked(
    conn: Conn, course_id: UUID, statuses: list[str], answers: dict[UUID, str]
) -> dict[int, bool]:
    """For each unit asked about, whether every answer was right."""
    asked: dict[int, bool] = {}
    for question in placement(conn, course_id, statuses)["questions"]:
        given = answers.get(question["version_id"])
        if given is None:
            continue
        activity = curriculum.version(conn, question["version_id"], statuses)
        right = bool(activity and activity["body"]["answer"] == [given])
        asked[question["unit"]] = asked.get(question["unit"], True) and right
    return asked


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
    enrolment = enrolment_for(conn, course_id)
    done = solved(conn, enrolment["id"])
    lessons = curriculum.lessons(conn, course_id, statuses)
    current_found = False
    units = []
    for n, unit in enumerate(curriculum.units(conn, course_id)):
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
        elif n < enrolment["first_unit"]:
            state = "skipped"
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
    skipped = {u["id"] for u in curriculum.units(conn, course_id)[: enrolment["first_unit"]]}
    following = next(
        (
            x
            for x in lessons
            if x["unit_id"] not in skipped and not done.issuperset(x["activity_ids"])
        ),
        None,
    )
    words = conn.execute(
        "select count(*)::int as n from card where enrolment_id = %s and due_at <= now()",
        [enrolment["id"]],
    ).fetchone()
    return {
        "today": progress.goal(conn, enrolment),
        "words_due": words["n"] if words else 0,
        "weak": [{"name": w["name"]} for w in weakest(conn, enrolment["id"], 2)],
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


def full_progress(conn: Conn, course_id: UUID, statuses: list[str]) -> dict[str, Any]:
    enrolment = enrolment_for(conn, course_id)
    done = solved(conn, enrolment["id"])
    lessons = curriculum.lessons(conn, course_id, statuses)
    finished = [x for x in lessons if done.issuperset(x["activity_ids"])]
    left = sum(x["minutes"] for x in lessons) - sum(x["minutes"] for x in finished)
    return progress.overview(conn, enrolment, len(finished), len(lessons), left) | {
        "weak": [{"name": w["name"]} for w in weakest(conn, enrolment["id"])]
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
