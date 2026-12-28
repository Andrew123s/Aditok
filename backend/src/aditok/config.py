import sys
from functools import lru_cache
from pathlib import Path
from typing import Any, Literal

from pydantic import BaseModel, SecretStr, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

# Where migrations and content are: beside src, or inside the packaged server.
ROOT = Path(getattr(sys, "_MEIPASS", Path(__file__).parents[2]))


class ProviderConfig(BaseModel):
    """One hosted model behind an OpenAI-compatible chat endpoint. Prices are USD per 1M tokens."""

    name: str
    base_url: str
    api_key: SecretStr
    model: str
    price_in: float
    price_out: float
    timeout_s: float = 20
    # Sent with every request, for settings only some models have, such as reasoning_effort.
    options: dict[str, Any] = {}
    # True where the provider may keep what is sent and improve its products with it.
    learns_from_content: bool = False
    # Can look at pictures.
    sees: bool = False
    # Good enough to give advice in its own words.
    careful: bool = False


def groq(
    key: SecretStr,
    name: str,
    model: str,
    price: tuple[float, float] = (0, 0),
    sees: bool = False,
    careful: bool = False,
    **options: str,
) -> ProviderConfig:
    return ProviderConfig(
        name=f"groq-{name}",
        base_url="https://api.groq.com/openai/v1",
        api_key=key,
        model=model,
        price_in=price[0],
        price_out=price[1],
        options=options,
        sees=sees,
        careful=careful,
    )


def groq_models(key: SecretStr) -> list[ProviderConfig]:
    return [
        groq(
            key, "120b", "openai/gpt-oss-120b", (0.15, 0.60), careful=True, reasoning_effort="low"
        ),
        groq(key, "20b", "openai/gpt-oss-20b", (0.075, 0.30), reasoning_effort="low"),
        groq(key, "qwen", "qwen/qwen3.8-27b", (0.80, 4.00), sees=True, reasoning_effort="none"),
    ]


def groq_listeners(key: SecretStr) -> list[ProviderConfig]:
    """A fast one for the reply and a careful one as a second opinion."""
    return [
        groq(key, "whisper-turbo", "whisper-large-v3-turbo", language="de"),
        groq(key, "whisper", "whisper-large-v3", language="de"),
    ]


def google_models(key: SecretStr) -> list[ProviderConfig]:
    """Gemini's free tier, for a key without billing. The quick one comes first, for talking."""
    return [
        google(key, "lite", "gemini-3.5-flash-lite"),
        google(key, "helium", "gemini-helium", careful=True),
    ]


def google(key: SecretStr, name: str, model: str, careful: bool = False) -> ProviderConfig:
    return ProviderConfig(
        name=f"google-{name}",
        base_url="https://generativelanguage.googleapis.com/v1beta/openai",
        api_key=key,
        model=model,
        price_in=0,
        price_out=0,
        options={"reasoning_effort": "minimal"},
        learns_from_content=True,
        sees=True,
        careful=careful,
    )


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="ADITOK_", env_file=".env", extra="ignore")

    environment: Literal["local", "staging", "production"] = "local"
    database_url: str = "postgresql://aditok_owner:local@localhost/aditok"

    # "local" issues its own guest tokens for development. Everywhere else Supabase signs people in.
    sign_in: Literal["local", "supabase"] = "local"
    local_token_secret: SecretStr = SecretStr("local-development-only-not-a-real-secret")
    supabase_url: str = ""
    supabase_service_key: SecretStr = SecretStr("")

    # The usual set-up needs only these keys. Each model at Groq has its own daily limit.
    groq_key: SecretStr | None = None
    google_key: SecretStr | None = None
    # Tried in order, instead of the usual set-up. Empty means AI is off and lessons still work.
    ai_providers: list[ProviderConfig] = []
    # Speech recognition, fast one first. Without them learners type to the tutor.
    ai_listeners: list[ProviderConfig] = []
    # Holds the voice model, see voice.py. Unset means sentences cannot be heard.
    voice_folder: Path | None = None
    # Unset means calls are recorded but not limited.
    ai_monthly_budget_usd: float | None = None

    @model_validator(mode="after")
    def safe_sign_in(self) -> "Settings":
        if self.sign_in == "local" and self.environment != "local":
            raise ValueError("local sign-in is only allowed in the local environment")
        if self.sign_in == "supabase" and not (
            self.supabase_url and self.supabase_service_key.get_secret_value()
        ):
            raise ValueError("Supabase sign-in needs its address and service key")
        return self

    @model_validator(mode="after")
    def usual_providers(self) -> "Settings":
        if not self.ai_providers:
            if self.groq_key:
                self.ai_providers = groq_models(self.groq_key)
                self.ai_listeners = groq_listeners(self.groq_key)
            if self.google_key:
                self.ai_providers = [
                    *self.ai_providers[:1],
                    *google_models(self.google_key),
                    *self.ai_providers[1:],
                ]
        if self.environment != "local" and any(p.learns_from_content for p in self.ai_providers):
            raise ValueError("a provider that learns from content is only for testing by the owner")
        return self

    @property
    def content_statuses(self) -> list[str]:
        """Content that has not passed the second-model check is visible in development only."""
        return ["checked", "published"] if self.environment == "local" else ["published"]


@lru_cache
def get_settings() -> Settings:
    return Settings()
