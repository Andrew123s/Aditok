"""The HTTP API."""

import logging
from collections.abc import AsyncIterator, Iterator
from contextlib import asynccontextmanager
from datetime import datetime
from typing import Annotated, Any, Literal
from uuid import UUID, uuid4
from zoneinfo import available_timezones

import httpx
from fastapi import Depends, FastAPI, Request, Response
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from pydantic import AfterValidator, AwareDatetime, BaseModel, ConfigDict, Field

from aditok import curriculum, identity, learning
from aditok.config import Settings, get_settings
from aditok.db import Conn, open_pool, session
from aditok.errors import ApiError

log = logging.getLogger("aditok")


def known_zone(name: str) -> str:
    if name not in available_timezones():
        raise ValueError("unknown time zone")
    return name


Name = Annotated[str, Field(min_length=1, max_length=60)]
Zone = Annotated[str, AfterValidator(known_zone)]


class Body(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class NewProfile(Body):
    display_name: Name
    time_zone: Zone = "UTC"
    age_confirmed: Literal[True]


class ProfileChange(Body):
    display_name: Name | None = None
    time_zone: Zone | None = None
    streaks_on: bool | None = None
    xp_on: bool | None = None
    reminders_on: bool | None = None
    keep_history: bool | None = None


class ConsentChoice(Body):
    purpose: Literal["recordings", "quality_review", "research", "training"]
    granted: bool


class NewEnrolment(Body):
    course_id: UUID
    goal: Annotated[str, Field(max_length=60)] | None = None
    daily_minutes: Annotated[int, Field(ge=5, le=240)] = 15


class Attempt(Body):
    id: UUID
    activity_version_id: UUID
    answer: Annotated[
        list[Annotated[str, Field(max_length=60)]], Field(min_length=1, max_length=30)
    ]
    help_used: bool = False
    duration_ms: Annotated[int, Field(ge=0, le=86_400_000)] = 0
    device_time: AwareDatetime


class Attempts(Body):
    attempts: Annotated[list[Attempt], Field(min_length=1, max_length=100)]


def signed_in(request: Request) -> UUID:
    scheme, _, token = request.headers.get("authorization", "").partition(" ")
    if scheme.lower() != "bearer" or not token:
        raise ApiError(401, "sign_in_required", "Please sign in.")
    sign_in: identity.SignIn = request.app.state.sign_in
    return sign_in.verify(token)


SignedIn = Annotated[UUID, Depends(signed_in)]


def own_rows(request: Request, profile_id: SignedIn) -> Iterator[Conn]:
    """A transaction limited to the signed-in learner, who must have a profile."""
    with session(request.app.state.pool, profile_id) as conn:
        if not identity.read_profile(conn):
            raise ApiError(401, "no_profile", "This account has no profile.")
        yield conn


# The transaction must finish before the reply is sent, or an app could be told that something
# was saved when it was not.
Own = Annotated[Conn, Depends(own_rows, scope="function")]


def create_app(settings: Settings | None = None, http: httpx.Client | None = None) -> FastAPI:
    settings = settings or get_settings()
    client = http or httpx.Client(timeout=20)
    visible = settings.content_statuses

    @asynccontextmanager
    async def lifespan(app: FastAPI) -> AsyncIterator[None]:
        app.state.pool = open_pool(settings.database_url)
        yield
        app.state.pool.close()
        client.close()

    app = FastAPI(title="Aditok", version="0.1.0", lifespan=lifespan)
    app.state.sign_in = identity.SignIn(settings, client)

    def problem(request: Request, status: int, code: str, message: str) -> JSONResponse:
        request_id = getattr(request.state, "request_id", None)
        return JSONResponse(
            {"code": code, "message": message, "request_id": request_id}, status_code=status
        )

    @app.middleware("http")
    async def tag(request: Request, call_next: Any) -> Response:
        request.state.request_id = str(uuid4())
        try:
            response: Response = await call_next(request)
        except Exception as error:
            # The type only: a message could hold what the learner wrote.
            log.error("request %s failed: %s", request.state.request_id, type(error).__name__)
            response = problem(request, 500, "server_error", "Something went wrong on our side.")
        response.headers["X-Request-Id"] = request.state.request_id
        return response

    @app.exception_handler(ApiError)
    async def api_error(request: Request, error: ApiError) -> JSONResponse:
        return problem(request, error.status, error.code, error.message)

    @app.exception_handler(RequestValidationError)
    async def invalid(request: Request, error: RequestValidationError) -> JSONResponse:
        where = ", ".join(".".join(map(str, e["loc"])) for e in error.errors())
        return problem(request, 422, "invalid_request", f"Check these fields: {where}")

    @app.get("/v1/health")
    def health(request: Request) -> dict[str, str]:
        with session(request.app.state.pool) as conn:
            conn.execute("select 1")
        return {"status": "ok"}

    @app.get("/v1/courses")
    def courses(request: Request) -> list[dict[str, Any]]:
        with session(request.app.state.pool) as conn:
            return curriculum.courses(conn)

    if settings.sign_in == "local":

        @app.post("/v1/guest", status_code=201)
        def guest(request: Request, body: NewProfile) -> dict[str, Any]:
            profile_id = identity.new_id()
            with session(request.app.state.pool, profile_id) as conn:
                identity.create_profile(conn, profile_id, body.display_name, body.time_zone)
            return {"token": request.app.state.sign_in.issue_local(profile_id)}

    else:

        @app.post("/v1/me", status_code=201)
        def create_me(
            request: Request, profile_id: SignedIn, body: NewProfile
        ) -> dict[str, Any] | None:
            """First visit after signing in with Supabase."""
            with session(request.app.state.pool, profile_id) as conn:
                if not identity.read_profile(conn):
                    identity.create_profile(conn, profile_id, body.display_name, body.time_zone)
                return identity.read_profile(conn)

    @app.get("/v1/me")
    def me(conn: Own) -> dict[str, Any] | None:
        return identity.read_profile(conn)

    @app.patch("/v1/me")
    def change_me(conn: Own, body: ProfileChange) -> dict[str, Any] | None:
        identity.update_profile(conn, body.model_dump(exclude_none=True))
        return identity.read_profile(conn)

    @app.delete("/v1/me", status_code=204)
    def delete_me(request: Request, conn: Own, profile_id: SignedIn) -> None:
        # The sign-in account goes last: if that fails, nothing here is committed either.
        identity.delete(conn)
        request.app.state.sign_in.forget(profile_id)

    @app.get("/v1/me/export")
    def export(conn: Own) -> dict[str, Any]:
        return identity.export(conn)

    @app.get("/v1/me/consents")
    def consents(conn: Own) -> dict[str, bool]:
        return identity.read_consents(conn)

    @app.put("/v1/me/consents")
    def choose_consent(conn: Own, profile_id: SignedIn, body: ConsentChoice) -> dict[str, bool]:
        identity.set_consent(conn, profile_id, body.purpose, body.granted)
        return identity.read_consents(conn)

    @app.post("/v1/enrolments", status_code=201)
    def enrol(conn: Own, profile_id: SignedIn, body: NewEnrolment) -> dict[str, Any]:
        if body.course_id not in {c["id"] for c in curriculum.courses(conn)}:
            raise ApiError(404, "course_not_found", "This course does not exist.")
        return learning.enrol(conn, profile_id, body.course_id, body.goal, body.daily_minutes)

    @app.get("/v1/home")
    def home(conn: Own, course_id: UUID) -> dict[str, Any]:
        return learning.home(conn, course_id, visible)

    @app.get("/v1/courses/{course_id}")
    def course(conn: Own, course_id: UUID) -> dict[str, Any]:
        return learning.course_map(conn, course_id, visible)

    @app.get("/v1/lessons/{lesson_id}")
    def lesson(conn: Own, lesson_id: UUID) -> dict[str, Any]:
        found = curriculum.lesson(conn, lesson_id, visible)
        if not found:
            raise ApiError(404, "lesson_not_found", "This lesson is not available.")
        done = learning.solved(conn, learning.enrolment_for(conn, found["course_id"])["id"])
        for activity in found["activities"]:
            activity["done"] = activity["id"] in done
        return found

    @app.post("/v1/attempts")
    def attempts(conn: Own, body: Attempts) -> dict[str, list[dict[str, Any]]]:
        def when(attempt: Attempt) -> datetime:
            return attempt.device_time

        results = {
            a.id: learning.submit(
                conn,
                visible,
                a.id,
                a.activity_version_id,
                a.answer,
                a.help_used,
                a.duration_ms,
                a.device_time,
            )
            for a in sorted(body.attempts, key=when)
        }
        return {"results": [results[a.id] for a in body.attempts]}

    return app
