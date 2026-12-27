"""The only place that talks to AI providers.

Tries providers in order, checks structured answers, keeps to the budget and records what each call
cost. Prompts and replies are never written to the database or the logs.
"""

import json
import time
from dataclasses import dataclass
from typing import Any

import httpx
import jsonschema
from psycopg_pool import ConnectionPool

from aditok.config import ProviderConfig
from aditok.db import Conn, session

REST_AFTER_FAILURES = 3
REST_SECONDS = 30


class AiUnavailable(Exception):
    """No provider could answer. Callers fall back to something that needs no AI."""


class BudgetReached(AiUnavailable):
    """This month's budget would be passed."""


def _wait(response: httpx.Response) -> float:
    """How long a provider at its limit asks to be left alone."""
    try:
        return max(float(response.headers.get("retry-after", REST_SECONDS)), 1)
    except ValueError:
        return REST_SECONDS


@dataclass(frozen=True)
class Reply:
    text: str
    data: Any
    provider: str


@dataclass
class Health:
    failures: int = 0
    resting_until: float = 0


class Gateway:
    def __init__(
        self,
        providers: list[ProviderConfig],
        pool: ConnectionPool[Conn],
        http: httpx.Client,
        monthly_budget_usd: float | None = None,
    ) -> None:
        self.providers, self.pool, self.http = providers, pool, http
        self.budget = monthly_budget_usd
        self.health = {p.name: Health() for p in providers}

    def chat(
        self,
        task: str,
        prompt_version: str,
        messages: list[dict[str, str]],
        *,
        schema: dict[str, Any] | None = None,
        max_tokens: int = 500,
    ) -> Reply:
        ready = [p for p in self.providers if self.health[p.name].resting_until <= time.monotonic()]
        over_budget = False
        for provider in ready:
            if not self._affordable(provider, messages, max_tokens):
                over_budget = True
                continue
            reply = self._try(provider, task, prompt_version, messages, schema, max_tokens)
            if reply:
                return reply
        if over_budget:
            raise BudgetReached(task)
        raise AiUnavailable(task)

    def _affordable(self, p: ProviderConfig, messages: list[dict[str, str]], out: int) -> bool:
        if self.budget is None:
            return True
        with session(self.pool) as conn:
            row = conn.execute(
                "select coalesce(sum(cost_usd), 0) as spent from ai_call "
                "where created_at >= date_trunc('month', now() at time zone 'utc') "
                "at time zone 'utc'"
            ).fetchone()
        spent = float(row["spent"]) if row else 0.0
        # A token is at least one byte, so this never underestimates the text.
        most_in = sum(len(m["content"].encode()) + 16 for m in messages)
        return spent + (most_in * p.price_in + out * p.price_out) / 1e6 <= self.budget

    def _try(
        self,
        p: ProviderConfig,
        task: str,
        prompt_version: str,
        messages: list[dict[str, str]],
        schema: dict[str, Any] | None,
        max_tokens: int,
    ) -> Reply | None:
        request: dict[str, Any] = {
            **p.options,
            "model": p.model,
            "messages": messages,
            "max_tokens": max_tokens,
        }
        if schema:
            request["response_format"] = {
                "type": "json_schema",
                "json_schema": {"name": task, "schema": schema, "strict": True},
            }
        started = time.monotonic()
        used = {"prompt_tokens": 0, "completion_tokens": 0}
        reply, outcome = None, "error"
        try:
            response = self.http.post(
                f"{p.base_url.rstrip('/')}/chat/completions",
                json=request,
                headers={"Authorization": f"Bearer {p.api_key.get_secret_value()}"},
                timeout=p.timeout_s,
            )
            response.raise_for_status()
            outcome = "bad_output"
            result = response.json()
            used |= {k: v for k, v in (result.get("usage") or {}).items() if k in used}
            text = result["choices"][0]["message"]["content"]
            if not isinstance(text, str) or not text.strip():
                raise ValueError("empty reply")
            data = json.loads(text) if schema else None
            if schema:
                jsonschema.validate(data, schema)
            reply, outcome = Reply(text, data, p.name), "ok"
        except httpx.TimeoutException:
            outcome = "timeout"
        except httpx.HTTPStatusError as error:
            if error.response.status_code == 429:
                outcome = "limited"
                self.health[p.name].resting_until = time.monotonic() + _wait(error.response)
        except httpx.HTTPError:
            outcome = "error"
        except (ValueError, LookupError, TypeError, AttributeError, jsonschema.ValidationError):
            pass  # outcome already says how far it got
        if outcome != "limited":
            self._note_health(p, reply is not None)
        self._record(p, task, prompt_version, used, time.monotonic() - started, outcome)
        return reply

    def _note_health(self, p: ProviderConfig, ok: bool) -> None:
        health = self.health[p.name]
        health.failures = 0 if ok else health.failures + 1
        if health.failures >= REST_AFTER_FAILURES:
            health.failures, health.resting_until = 0, time.monotonic() + REST_SECONDS

    def _record(
        self,
        p: ProviderConfig,
        task: str,
        prompt_version: str,
        used: dict[str, int],
        seconds: float,
        outcome: str,
    ) -> None:
        tokens_in, tokens_out = used["prompt_tokens"], used["completion_tokens"]
        with session(self.pool) as conn:
            conn.execute(
                "insert into ai_call (task, provider, model, prompt_version, tokens_in, "
                "tokens_out, cost_usd, delay_ms, outcome) "
                "values (%s, %s, %s, %s, %s, %s, %s, %s, %s)",
                [
                    task,
                    p.name,
                    p.model,
                    prompt_version,
                    tokens_in,
                    tokens_out,
                    (tokens_in * p.price_in + tokens_out * p.price_out) / 1e6,
                    round(seconds * 1000),
                    outcome,
                ],
            )
