from functools import lru_cache
from typing import Any, Literal

from pydantic import BaseModel, SecretStr, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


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


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="ADITOK_", env_file=".env", extra="ignore")

    environment: Literal["local", "staging", "production"] = "local"
    database_url: str = "postgresql://aditok_owner:local@localhost/aditok"

    # "local" issues its own guest tokens for development. Everywhere else Supabase signs people in.
    sign_in: Literal["local", "supabase"] = "local"
    local_token_secret: SecretStr = SecretStr("local-development-only-not-a-real-secret")
    supabase_url: str = ""
    supabase_service_key: SecretStr = SecretStr("")

    # Tried in order. Empty means AI features are off and lessons still work.
    ai_providers: list[ProviderConfig] = []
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

    @property
    def content_statuses(self) -> list[str]:
        """Content that has not passed the second-model check is visible in development only."""
        return ["checked", "published"] if self.environment == "local" else ["published"]


@lru_cache
def get_settings() -> Settings:
    return Settings()
