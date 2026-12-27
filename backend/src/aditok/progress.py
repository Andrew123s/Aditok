"""What the learner did and what it adds up to. Every number here comes from their own record."""

from datetime import date, datetime, timedelta
from typing import Any
from uuid import UUID
from zoneinfo import ZoneInfo

from aditok.db import Conn, Row

XP = {"review": 2, "conversation": 25, "writing": 15, "pronunciation": 5, "photo": 5}
REST_DAYS = 2
SKILLS = ("reading", "listening", "vocabulary", "writing", "speaking", "grammar")
ENOUGH = 4.0


def today(conn: Conn) -> date:
    row = conn.execute("select time_zone from profile").fetchone()
    return datetime.now(ZoneInfo(row["time_zone"] if row else "UTC")).date()


def log(conn: Conn, enrolment_id: UUID, kind: str, xp: int, seconds: int) -> None:
    conn.execute(
        "insert into practice_log (enrolment_id, kind, xp, seconds, local_date) "
        "values (%s, %s, %s, %s, %s)",
        [enrolment_id, kind, xp, min(seconds, 3600), today(conn)],
    )


def streak(days: set[date], now: date) -> int:
    """Days in a row with practice. Two free days in any seven do not break it."""
    missed: list[date] = []
    count, day = 0, now
    first = min(days, default=now)
    while day >= first:
        if day in days:
            count += 1
        elif day != now:  # today can still be practised
            missed = [m for m in missed if (m - day).days < 7]
            missed.append(day)
            if len(missed) > REST_DAYS:
                break
        day -= timedelta(days=1)
    return count


def _days(conn: Conn, enrolment_id: UUID) -> list[Row]:
    return conn.execute(
        "select local_date as day, sum(xp)::int as xp, sum(seconds)::int as seconds, "
        "count(*)::int as steps, count(*) filter (where kind = 'conversation')::int as talks, "
        "count(*) filter (where kind = 'review')::int as reviews "
        "from practice_log where enrolment_id = %s group by local_date order by local_date",
        [enrolment_id],
    ).fetchall()


def goal(conn: Conn, enrolment: Row) -> dict[str, Any]:
    now, rows = today(conn), _days(conn, enrolment["id"])
    current = next((r for r in rows if r["day"] == now), None)
    return {
        "minutes_today": round(current["seconds"] / 60) if current else 0,
        "minutes_goal": enrolment["daily_minutes"],
        "streak": streak({r["day"] for r in rows}, now),
        "xp": sum(r["xp"] for r in rows),
    }


def _skills(conn: Conn, enrolment_id: UUID) -> list[dict[str, Any]]:
    """Share of recent practice that went well, by skill, with how much it rests on."""
    rows = conn.execute(
        "select skill, sum(weight)::float as evidence, "
        "(sum(weight) filter (where success))::float as good, count(*)::int as answers from "
        "(select *, row_number() over (partition by skill order by occurred_at desc) as n "
        " from learning_event where enrolment_id = %s) recent where n <= 60 group by skill",
        [enrolment_id],
    )
    found = {r["skill"]: r for r in rows}
    out = []
    for skill in SKILLS:
        r = found.get(skill)
        evidence = r["evidence"] if r else 0.0
        out.append(
            {
                "skill": skill,
                "right": round((r["good"] or 0) / evidence, 2)
                if r and evidence >= ENOUGH
                else None,
                "answers": r["answers"] if r else 0,
                "unsure": round(1 / (1 + evidence / 6), 2),
            }
        )
    return out


def _challenges(rows: list[Row], now: date) -> list[dict[str, Any]]:
    def total(since: date, key: str) -> int:
        return sum(r[key] for r in rows if r["day"] >= since)

    week, month = now - timedelta(days=now.weekday()), now.replace(day=1)
    days = sum(r["day"] >= month for r in rows)
    return [
        {"period": "Today", "title": "Review 10 words", "done": total(now, "reviews"), "of": 10},
        {"period": "This week", "title": "Talk to Mara 3 times", "done": total(week, "talks")}
        | {"of": 3},
        {"period": "This month", "title": "Practise on 12 days", "done": days, "of": 12},
    ]


def _achievements(
    conn: Conn, enrolment_id: UUID, lessons_done: int, lessons: int
) -> list[dict[str, Any]]:
    r = conn.execute(
        "select (select count(*) from conversation where enrolment_id = %(e)s "
        "  and ended_at is not null and report is not null) as talks, "
        "(select count(distinct scene_key) from conversation where enrolment_id = %(e)s "
        "  and goal_met) as goals, "
        "(select count(*) from conversation c where enrolment_id = %(e)s and goal_met and "
        "  not exists (select from turn where conversation_id = c.id and help_used)) as alone, "
        "(select count(*) from card where enrolment_id = %(e)s and stability >= 21) as strong, "
        "(select count(*) from writing where enrolment_id = %(e)s) as texts, "
        "(select count(*) from item_state where enrolment_id = %(e)s "
        "  and status = 'mastered') as mastered",
        {"e": enrolment_id},
    ).fetchone()
    assert r  # noqa: S101
    goals = [
        ("First lesson finished", lessons_done, 1),
        ("First conversation with Mara", r["talks"], 1),
        ("Reached a goal in German without a hint", r["alone"], 1),
        ("Wrote five texts", r["texts"], 5),
        ("Reached the goal of five scenes", r["goals"], 5),
        ("Ten grammar points or words mastered", r["mastered"], 10),
        ("50 words that stay for three weeks", r["strong"], 50),
        ("Every A1 lesson finished", lessons_done, lessons),
    ]
    return [{"title": t, "done": min(n, of), "of": of} for t, n, of in goals]


def readiness(conn: Conn, enrolment_id: UUID) -> dict[str, str]:
    """For each scene: ready means its goal was reached without help."""
    rows = conn.execute(
        "select scene_key, bool_or(goal_met) as met, bool_or(goal_met and not exists "
        "(select from turn t where t.conversation_id = c.id and t.help_used)) as alone "
        "from conversation c where enrolment_id = %s and ended_at is not null group by scene_key",
        [enrolment_id],
    )
    return {
        r["scene_key"]: "ready" if r["alone"] else "with help" if r["met"] else "not yet"
        for r in rows
    }


def path(enrolment: Row, minutes_left: int, rows: list[Row], now: date) -> dict[str, Any]:
    """When the course ends at the daily goal, and at the real pace of the last two weeks."""
    pace = sum(r["seconds"] for r in rows if (now - r["day"]).days < 14) / 60 / 14
    # Lessons need repeating: reviews and talking take about as long again as the lessons.
    need = minutes_left * 2.5

    def end(per_day: float) -> date | None:
        return now + timedelta(days=round(need / per_day)) if per_day >= 1 else None

    planned = end(enrolment["daily_minutes"])
    wanted = enrolment["goal_date"]
    days = max(1, (wanted - now).days) if wanted else 0
    return {
        "goal": enrolment["goal"],
        "goal_date": wanted,
        "at_goal": planned,
        "at_pace": end(pace),
        "minutes_needed": round(need / days) if wanted else None,
    }


def overview(
    conn: Conn, enrolment: Row, lessons_done: int, lessons_total: int, minutes_left: int
) -> dict[str, Any]:
    now, rows = today(conn), _days(conn, enrolment["id"])
    recordings = conn.execute(
        "select count(*)::int as n from practice_log where enrolment_id = %s "
        "and kind = 'pronunciation'",
        [enrolment["id"]],
    ).fetchone()
    week = [now - timedelta(days=n) for n in range(6, -1, -1)]
    by_day = {r["day"]: r for r in rows}
    month = [r for r in rows if (now - r["day"]).days < 30]
    return {
        **goal(conn, enrolment),
        "week": [
            {"day": d, "minutes": round(by_day[d]["seconds"] / 60) if d in by_day else 0}
            for d in week
        ],
        "month": {
            "days": len(month),
            "minutes": round(sum(r["seconds"] for r in month) / 60),
            "talks": sum(r["talks"] for r in month),
            "reviews": sum(r["reviews"] for r in month),
        },
        "minutes_total": round(sum(r["seconds"] for r in rows) / 60),
        "lessons_done": lessons_done,
        "lessons_total": lessons_total,
        "skills": _skills(conn, enrolment["id"]),
        "recordings": recordings["n"] if recordings else 0,
        "challenges": _challenges(rows, now),
        "achievements": _achievements(conn, enrolment["id"], lessons_done, lessons_total),
        "path": path(enrolment, minutes_left, rows, now),
    }
