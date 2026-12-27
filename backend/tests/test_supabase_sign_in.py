from datetime import UTC, datetime, timedelta
from types import SimpleNamespace
from uuid import uuid4

import httpx
import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import ec
from fastapi.testclient import TestClient

from aditok.config import Settings
from aditok.main import create_app

BASE = "https://example.supabase.co"
KEY = ec.generate_private_key(ec.SECP256R1())


def token(user, key=KEY, **changes):
    claims = {
        "sub": str(user),
        "aud": "authenticated",
        "iss": f"{BASE}/auth/v1",
        "exp": datetime.now(UTC) + timedelta(minutes=5),
    } | changes
    return {"Authorization": f"Bearer {jwt.encode(claims, key, algorithm='ES256')}"}


@pytest.fixture
def supabase(database, monkeypatch):
    calls, state = [], SimpleNamespace(status=200)

    def handle(request):
        calls.append((request.method, request.url.path))
        return httpx.Response(state.status)

    monkeypatch.setattr(
        jwt.PyJWKClient,
        "get_signing_key_from_jwt",
        lambda self, value: SimpleNamespace(key=KEY.public_key()),
    )
    settings = Settings(
        database_url=database,
        sign_in="supabase",
        supabase_url=BASE,
        supabase_service_key="service",
        _env_file=None,
    )
    http = httpx.Client(transport=httpx.MockTransport(handle))
    with TestClient(create_app(settings, http)) as client:
        yield SimpleNamespace(client=client, calls=calls, state=state)


def test_first_visit_creates_a_profile_once(supabase):
    who = token(uuid4())
    assert supabase.client.get("/v1/me", headers=who).json()["code"] == "no_profile"
    for name in ("Ada", "Again"):
        reply = supabase.client.post(
            "/v1/me", headers=who, json={"display_name": name, "age_confirmed": True}
        )
        assert reply.json()["display_name"] == "Ada"


@pytest.mark.parametrize(
    "changes",
    [
        {"exp": datetime(2020, 1, 1, tzinfo=UTC)},
        {"aud": "anon"},
        {"iss": "https://elsewhere.example/auth/v1"},
        {"key": ec.generate_private_key(ec.SECP256R1())},
    ],
)
def test_bad_tokens_are_refused(supabase, changes):
    reply = supabase.client.get("/v1/me", headers=token(uuid4(), **changes))
    assert reply.json()["code"] == "sign_in_required"


def test_there_is_no_guest_shortcut(supabase):
    reply = supabase.client.post("/v1/guest", json={"display_name": "Eve", "age_confirmed": True})
    assert reply.status_code == 404


def test_deletion_also_removes_the_sign_in_account(supabase):
    user = uuid4()
    who = token(user)
    supabase.client.post("/v1/me", headers=who, json={"display_name": "A", "age_confirmed": True})
    supabase.state.status = 500
    assert supabase.client.delete("/v1/me", headers=who).status_code == 502
    assert supabase.client.get("/v1/me", headers=who).status_code == 200
    supabase.state.status = 200
    assert supabase.client.delete("/v1/me", headers=who).status_code == 204
    assert supabase.calls[-1] == ("DELETE", f"/auth/v1/admin/users/{user}")
    assert supabase.client.get("/v1/me", headers=who).status_code == 401
