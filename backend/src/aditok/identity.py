"""Profiles, preferences, consent, export and deletion."""

from datetime import UTC, datetime, timedelta
from typing import Any
from uuid import UUID, uuid4

import httpx
import jwt
from psycopg.sql import SQL, Identifier

from aditok.config import Settings
from aditok.db import Conn, Row
from aditok.errors import ApiError

NOTICE_VERSION = "2026-12"


class SignIn:
    """Turns a bearer token into a learner id."""

    def __init__(self, settings: Settings, http: httpx.Client) -> None:
        self.settings, self.http = settings, http
        self.keys = (
            jwt.PyJWKClient(f"{settings.supabase_url}/auth/v1/.well-known/jwks.json")
            if settings.sign_in == "supabase"
            else None
        )

    def issue_local(self, profile_id: UUID) -> str:
        now = datetime.now(UTC)
        claims = {
            "sub": str(profile_id),
            "aud": "authenticated",
            "iat": now,
            "exp": now + timedelta(days=30),
        }
        return jwt.encode(
            claims, self.settings.local_token_secret.get_secret_value(), algorithm="HS256"
        )

    def verify(self, token: str) -> UUID:
        try:
            if self.keys:
                key: Any = self.keys.get_signing_key_from_jwt(token).key
                claims = jwt.decode(
                    token,
                    key,
                    algorithms=["ES256", "RS256"],
                    audience="authenticated",
                    issuer=f"{self.settings.supabase_url}/auth/v1",
                    options={"require": ["exp", "sub"]},
                )
            else:
                claims = jwt.decode(
                    token,
                    self.settings.local_token_secret.get_secret_value(),
                    algorithms=["HS256"],
                    audience="authenticated",
                    options={"require": ["exp", "sub"]},
                )
            return UUID(claims["sub"])
        except (jwt.PyJWTError, ValueError) as error:
            raise ApiError(401, "sign_in_required", "Please sign in again.") from error

    def forget(self, profile_id: UUID) -> None:
        """Removes the sign-in account itself. Local sign-in keeps none."""
        if self.settings.sign_in != "supabase":
            return
        key = self.settings.supabase_service_key.get_secret_value()
        response = self.http.delete(
            f"{self.settings.supabase_url}/auth/v1/admin/users/{profile_id}",
            headers={"apikey": key, "Authorization": f"Bearer {key}"},
        )
        if response.status_code not in (200, 204, 404):
            raise ApiError(502, "deletion_failed", "The account could not be deleted. Try again.")


def create_profile(conn: Conn, profile_id: UUID, name: str, time_zone: str) -> None:
    conn.execute(
        "insert into profile (id, display_name, time_zone, age_confirmed_at) "
        "values (%s, %s, %s, now())",
        [profile_id, name, time_zone],
    )
    conn.execute("insert into preference (profile_id) values (%s)", [profile_id])


def new_id() -> UUID:
    return uuid4()


def read_profile(conn: Conn) -> Row | None:
    return conn.execute(
        "select p.id, display_name, interface_language, time_zone, streaks_on, xp_on, "
        "reminders_on, keep_history, corrections, slow_speech, immersion "
        "from profile p join preference on profile_id = p.id"
    ).fetchone()


PROFILE_FIELDS = {"display_name", "time_zone"}


def update_profile(conn: Conn, changes: dict[str, Any]) -> None:
    for table, fields in (
        ("profile", {k: v for k, v in changes.items() if k in PROFILE_FIELDS}),
        ("preference", {k: v for k, v in changes.items() if k not in PROFILE_FIELDS}),
    ):
        if fields:
            sets = SQL(", ").join(SQL("{} = %s").format(Identifier(k)) for k in fields)
            conn.execute(
                SQL("update {} set {}, updated_at = now()").format(Identifier(table), sets),
                list(fields.values()),
            )


def read_consents(conn: Conn) -> dict[str, bool]:
    rows = conn.execute(
        "select distinct on (purpose) purpose, granted from consent order by purpose, id desc"
    )
    chosen = {row["purpose"]: row["granted"] for row in rows}
    return {
        p: chosen.get(p, False) for p in ("recordings", "quality_review", "research", "training")
    }


def set_consent(conn: Conn, profile_id: UUID, purpose: str, granted: bool) -> None:
    conn.execute(
        "insert into consent (profile_id, purpose, granted, notice_version) "
        "values (%s, %s, %s, %s)",
        [profile_id, purpose, granted, NOTICE_VERSION],
    )


EXPORTED = (
    "profile",
    "preference",
    "consent",
    "enrolment",
    "attempt",
    "learning_event",
    "item_state",
    "card",
    "conversation",
    "turn",
    "writing",
    "tutor_memory",
    "practice_log",
    "content_report",
)


def export(conn: Conn) -> dict[str, list[Row]]:
    """Everything held about the learner. Row rules limit each table to their own rows."""
    return {
        table: conn.execute(SQL("select * from {}").format(Identifier(table))).fetchall()
        for table in EXPORTED
    }


def delete(conn: Conn) -> None:
    conn.execute("delete from profile")
