import json
import os
from datetime import UTC, datetime
from uuid import uuid4

import psycopg
import pytest
from fastapi.testclient import TestClient

from aditok.config import Settings
from aditok.content import FOLDER, load
from aditok.main import create_app
from aditok.migrate import migrate

URL = os.environ.get("TEST_DATABASE_URL", "postgresql://aditok_owner:local@localhost/aditok_test")


@pytest.fixture(scope="session")
def course():
    return json.loads((FOLDER / "de-from-en.json").read_text())


@pytest.fixture(scope="session")
def database(course):
    if not URL.rsplit("/", 1)[1].endswith("_test"):
        raise RuntimeError("tests empty their database, so its name must end in _test")
    with psycopg.connect(URL, autocommit=True) as conn:
        conn.execute("drop schema public cascade")
        conn.execute("create schema public")
    migrate(URL)
    load(URL, course)
    return URL


@pytest.fixture(scope="session")
def client(database):
    with TestClient(create_app(Settings(database_url=database, _env_file=None))) as client:
        yield client


class Learner:
    def __init__(self, client, name="Ada"):
        reply = client.post("/v1/guest", json={"display_name": name, "age_confirmed": True})
        assert reply.status_code == 201, reply.text
        self.client, self.headers = client, {"Authorization": f"Bearer {reply.json()['token']}"}
        self.course = client.get("/v1/courses").json()[0]["id"]

    def call(self, method, path, **kw):
        return self.client.request(method, f"/v1{path}", headers=self.headers, **kw)

    def join(self):
        assert self.call("POST", "/enrolments", json={"course_id": self.course}).status_code == 201
        return self

    def home(self):
        return self.call("GET", f"/home?course_id={self.course}").json()

    def map(self):
        return self.call("GET", f"/courses/{self.course}").json()

    def lesson(self, unit=0):
        return self.call("GET", f"/lessons/{self.map()['units'][unit]['lessons'][0]['id']}").json()

    def answer(self, activity, words, **extra):
        body = {
            "id": str(uuid4()),
            "activity_version_id": activity["version_id"],
            "answer": words,
            "device_time": datetime.now(UTC).isoformat(),
        } | extra
        return self.call("POST", "/attempts", json={"attempts": [body]})


@pytest.fixture
def learner(client):
    return Learner(client).join()


@pytest.fixture
def new_learner(client):
    return lambda name="Ben": Learner(client, name)
