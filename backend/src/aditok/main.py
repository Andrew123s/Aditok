"""The HTTP API."""

import logging
from collections.abc import AsyncIterator, Iterator
from contextlib import asynccontextmanager
from datetime import date, datetime
from typing import Annotated, Any, Literal
from uuid import UUID, uuid4
from zoneinfo import available_timezones

import httpx
from fastapi import Depends, FastAPI, Form, Query, Request, Response, UploadFile
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from pydantic import AfterValidator, AwareDatetime, BaseModel, ConfigDict, Field

from aditok import curriculum, identity, learning, library, progress, tutor
from aditok.ai_gateway import Gateway
from aditok.config import Settings, get_settings
from aditok.corrections import AGREE
from aditok.db import Conn, open_pool, session
from aditok.errors import ApiError
from aditok.voice import Ears, Voice

log = logging.getLogger("aditok")
MOST_BYTES = 3_000_000
PICTURES = {b"\xff\xd8\xff": "image/jpeg", b"\x89PNG": "image/png"}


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
    corrections: Literal["immediate", "important", "end"] | None = None
    slow_speech: bool | None = None
    immersion: bool | None = None


class ConsentChoice(Body):
    purpose: Literal["recordings", "quality_review", "research", "training"]
    granted: bool


class NewEnrolment(Body):
    course_id: UUID
    goal: Annotated[str, Field(max_length=60)] | None = None
    daily_minutes: Annotated[int, Field(ge=5, le=240)] = 15
    goal_date: date | None = None


class Attempt(Body):
    id: UUID
    activity_version_id: UUID
    answer: Annotated[
        list[Annotated[str, Field(max_length=300)]], Field(min_length=1, max_length=30)
    ]
    help_used: bool = False
    duration_ms: Annotated[int, Field(ge=0, le=86_400_000)] = 0
    device_time: AwareDatetime


class Placement(Body):
    course_id: UUID
    answers: dict[UUID, Annotated[str, Field(max_length=60)]]


class Review(Body):
    answer: Literal["again", "hard", "good", "easy"]


class SavedWord(Body):
    course_id: UUID
    target: Annotated[str, Field(min_length=1, max_length=200)]
    meaning: Annotated[str, Field(min_length=1, max_length=300)]
    source: Literal["mara", "photo", "reading", "own"] = "own"


class NewConversation(Body):
    course_id: UUID
    scene: Annotated[str, Field(max_length=40)]


class Help(Body):
    kind: Literal["starter", "answer"]


class NewWriting(Body):
    course_id: UUID
    task: Annotated[str, Field(min_length=1, max_length=300)]
    text: Annotated[str, Field(min_length=3, max_length=2000)]


class NewMemory(Body):
    course_id: UUID
    text: Annotated[str, Field(min_length=1, max_length=300)]


class Recording(Body):
    course_id: UUID
    seconds: Annotated[int, Field(ge=1, le=600)]


class ContentReport(Body):
    target: Annotated[str, Field(min_length=1, max_length=80)]
    reason: Annotated[str, Field(min_length=1, max_length=500)]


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
        app.state.gateway = Gateway(
            settings.ai_providers,
            app.state.pool,
            client,
            settings.ai_monthly_budget_usd,
            settings.ai_listeners,
        )
        app.state.tutor = tutor.Tutor(app.state.gateway, app.state.pool, ears)
        yield
        app.state.pool.close()
        client.close()

    app = FastAPI(title="Aditok", version="0.1.0", lifespan=lifespan)
    app.state.sign_in = identity.SignIn(settings, client)
    voice = Voice(settings.voice_folder) if settings.voice_folder else None
    ears = Ears(settings.voice_folder) if settings.voice_folder else None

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
        return learning.enrol(
            conn, profile_id, body.course_id, body.goal, body.daily_minutes, body.goal_date
        )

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

    @app.get("/v1/practice")
    def practice(conn: Own, course_id: UUID, skill: str = "mixed") -> dict[str, Any]:
        return learning.practice(conn, course_id, visible, skill)

    @app.get("/v1/placement")
    def placement(conn: Own, course_id: UUID) -> dict[str, Any]:
        return learning.placement(conn, course_id, visible)

    @app.post("/v1/placement")
    def place(conn: Own, body: Placement) -> dict[str, Any]:
        return learning.place(conn, body.course_id, visible, body.answers)

    @app.post("/v1/placement/check")
    def check_placement(conn: Own, body: Placement) -> dict[str, bool]:
        return learning.all_right(conn, body.course_id, visible, body.answers)

    @app.get("/v1/progress")
    def my_progress(conn: Own, course_id: UUID) -> dict[str, Any]:
        return learning.full_progress(conn, course_id, visible)

    def enrolled(conn: Conn, course_id: UUID) -> UUID:
        found: UUID = learning.enrolment_for(conn, course_id)["id"]
        return found

    @app.get("/v1/words")
    def words(conn: Own, course_id: UUID) -> list[dict[str, Any]]:
        return library.words(conn, enrolled(conn, course_id))

    @app.get("/v1/words/due")
    def due(conn: Own, course_id: UUID) -> list[dict[str, Any]]:
        return library.due(conn, enrolled(conn, course_id))

    @app.post("/v1/words", status_code=201)
    def save_word(conn: Own, body: SavedWord) -> None:
        library.save(conn, enrolled(conn, body.course_id), body.target, body.meaning, body.source)

    @app.post("/v1/words/{card_id}/review")
    def review(conn: Own, card_id: UUID, body: Review) -> dict[str, Any]:
        result = library.review(conn, card_id, body.answer)
        row = conn.execute("select enrolment_id from card where id = %s", [card_id]).fetchone()
        if row:
            progress.log(conn, row["enrolment_id"], "review", progress.XP["review"], 8)
        return result

    @app.delete("/v1/words/{card_id}", status_code=204)
    def remove_word(conn: Own, card_id: UUID) -> None:
        library.remove(conn, card_id)

    def sound(text: str, slow: bool) -> Response:
        if not voice or not voice.ready:
            raise ApiError(503, "no_voice", "Mara's voice is not installed.")
        return Response(voice.say(text, slow), media_type="audio/wav")

    @app.get("/v1/speech")
    def speech(
        me: SignedIn, text: Annotated[str, Query(min_length=1, max_length=400)], slow: bool = False
    ) -> Response:
        return sound(text, slow)

    @app.get("/v1/exercises/{version_id}/sound")
    def exercise_sound(conn: Own, version_id: UUID, slow: bool = False) -> Response:
        found = curriculum.version(conn, version_id, visible)
        if not found or "speech" not in found["body"]:
            raise ApiError(404, "activity_not_found", "There is nothing to hear.")
        return sound(found["body"]["speech"], slow)

    @app.get("/v1/scenes")
    def scenes(conn: Own, course_id: UUID) -> list[dict[str, Any]]:
        state = progress.readiness(conn, enrolled(conn, course_id))
        return [
            {k: s[k] for k in ("key", "group", "title", "goal")}
            | {"readiness": state.get(s["key"], "new")}
            for s in tutor.SCENES
        ]

    def mara(request: Request) -> tutor.Tutor:
        found: tutor.Tutor = request.app.state.tutor
        return found

    @app.post("/v1/conversations", status_code=201)
    def start_talk(request: Request, me: SignedIn, body: NewConversation) -> dict[str, Any]:
        return mara(request).start(me, body.course_id, body.scene)

    @app.post("/v1/conversations/{conversation_id}/turns")
    def talk(
        request: Request,
        me: SignedIn,
        conversation_id: UUID,
        text: Annotated[str | None, Form(max_length=1000)] = None,
        spoken_ms: Annotated[int | None, Form(ge=0, le=300_000)] = None,
        help_used: Annotated[bool, Form()] = False,
        sound: UploadFile | None = None,
    ) -> dict[str, Any]:
        heard = sound.file.read(MOST_BYTES + 1) if sound else None
        if heard and len(heard) > MOST_BYTES:
            raise ApiError(413, "too_long", "That recording is too long.")
        return mara(request).answer(me, conversation_id, text, heard, spoken_ms, help_used)

    @app.post("/v1/turns/{turn_id}/check")
    def check(request: Request, me: SignedIn, turn_id: UUID) -> dict[str, Any]:
        return mara(request).check(me, turn_id)

    @app.post("/v1/turns/{turn_id}/corrections/{number}/again")
    def say_again(
        request: Request, me: SignedIn, turn_id: UUID, number: int, sound: UploadFile
    ) -> dict[str, Any]:
        heard = sound.file.read(MOST_BYTES + 1)
        if len(heard) > MOST_BYTES or number < 0:
            raise ApiError(413, "too_long", "That recording is too long.")
        return mara(request).again(me, turn_id, number, heard)

    @app.post("/v1/turns/{turn_id}/dispute", status_code=204)
    def dispute(conn: Own, turn_id: UUID) -> None:
        tutor.dispute(conn, turn_id)

    @app.post("/v1/conversations/{conversation_id}/help")
    def help_me(
        request: Request, me: SignedIn, conversation_id: UUID, body: Help
    ) -> dict[str, Any]:
        return mara(request).help(me, conversation_id, body.kind)

    @app.post("/v1/conversations/{conversation_id}/end")
    def end_talk(request: Request, me: SignedIn, conversation_id: UUID) -> dict[str, Any]:
        return mara(request).end(me, conversation_id)

    @app.get("/v1/conversations")
    def talks(conn: Own, course_id: UUID) -> list[dict[str, Any]]:
        return tutor.history(conn, enrolled(conn, course_id))

    @app.get("/v1/conversations/{conversation_id}")
    def one_talk(conn: Own, conversation_id: UUID) -> dict[str, Any]:
        row = conn.execute(
            "select * from conversation where id = %s and ended_at is not null", [conversation_id]
        ).fetchone()
        if not row:
            raise ApiError(404, "conversation_not_found", "This conversation is gone.")
        return tutor.report_view(row, tutor.turns(conn, conversation_id))

    @app.delete("/v1/conversations/{conversation_id}", status_code=204)
    def delete_talk(conn: Own, conversation_id: UUID) -> None:
        conn.execute("delete from conversation where id = %s", [conversation_id])

    @app.post("/v1/writings", status_code=201)
    def write(request: Request, me: SignedIn, body: NewWriting) -> dict[str, Any]:
        return mara(request).read_writing(me, body.course_id, body.task, body.text)

    @app.get("/v1/writings")
    def writings(conn: Own, course_id: UUID) -> list[dict[str, Any]]:
        return conn.execute(
            "select id, task, text, feedback, created_at from writing where enrolment_id = %s "
            "order by created_at desc limit 50",
            [enrolled(conn, course_id)],
        ).fetchall()

    @app.post("/v1/photos")
    def photo(
        request: Request,
        me: SignedIn,
        course_id: Annotated[UUID, Form()],
        picture: UploadFile,
    ) -> dict[str, Any]:
        content = picture.file.read(MOST_BYTES + 1)
        kind = next((k for start, k in PICTURES.items() if content.startswith(start)), None)
        if not kind or len(content) > MOST_BYTES:
            raise ApiError(422, "bad_picture", "Use a JPEG or PNG photo of at most 3 MB.")
        return mara(request).look(me, course_id, content, kind)

    @app.post("/v1/recordings", status_code=204)
    def recorded(conn: Own, body: Recording) -> None:
        """Only that a recording was compared. The recording itself never leaves the device."""
        progress.log(
            conn,
            enrolled(conn, body.course_id),
            "pronunciation",
            progress.XP["pronunciation"],
            body.seconds,
        )

    @app.get("/v1/memories")
    def memories(conn: Own, course_id: UUID) -> list[dict[str, Any]]:
        return tutor.memories(conn, enrolled(conn, course_id))

    @app.post("/v1/memories", status_code=201)
    def remember(conn: Own, body: NewMemory) -> None:
        tutor.remember(conn, enrolled(conn, body.course_id), body.text)

    @app.delete("/v1/memories/{memory_id}", status_code=204)
    def forget(conn: Own, memory_id: UUID) -> None:
        tutor.forget(conn, memory_id)

    @app.post("/v1/reports", status_code=201)
    def report(conn: Own, profile_id: SignedIn, body: ContentReport) -> None:
        conn.execute(
            "insert into content_report (profile_id, target, reason) values (%s, %s, %s)",
            [profile_id, body.target, body.reason],
        )

    @app.get("/v1/abilities")
    def abilities(request: Request, me: SignedIn) -> dict[str, bool]:
        """What this server can do now, so the app offers nothing that cannot work."""
        gateway: Gateway = request.app.state.gateway
        return {
            "mara": bool(gateway.providers),
            "corrections": len(gateway.providers) >= AGREE,
            "hears": bool(gateway.listeners or (ears and ears.ready)),
            "speaks": bool(voice and voice.ready),
            "sees": any(p.sees for p in gateway.providers),
        }

    return app
