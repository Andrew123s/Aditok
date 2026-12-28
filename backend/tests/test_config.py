import pytest
from pydantic import ValidationError

from aditok.config import Settings


def names(**keys):
    return [p.name for p in Settings(_env_file=None, **keys).ai_providers]


def test_google_takes_over_right_after_groq():
    assert names() == []
    assert names(groq_key="a") == ["groq-120b", "groq-20b", "groq-qwen"]
    assert names(groq_key="a", google_key="b")[:2] == ["groq-120b", "google-lite"]
    assert names(google_key="b") == ["google-lite", "google-helium"]


def test_the_free_google_key_is_for_testing_only():
    supabase = {"sign_in": "supabase", "supabase_url": "https://x", "supabase_service_key": "y"}
    with pytest.raises(ValidationError, match="learns from content"):
        Settings(_env_file=None, environment="production", google_key="b", **supabase)
