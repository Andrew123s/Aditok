"""Marks answers by rules. No AI is involved."""

from dataclasses import dataclass
from typing import Any, Literal

Outcome = Literal["correct", "form", "order", "wrong"]

# How much one answer proves, by kind of activity. Starting values from the learning engine plan.
WEIGHT = {"choose": 0.3, "build": 0.6}


@dataclass(frozen=True)
class Mark:
    outcome: Outcome
    message: str

    @property
    def correct(self) -> bool:
        return self.outcome == "correct"


def mark(kind: str, body: dict[str, Any], answer: list[str]) -> Mark:
    right: list[str] = body["answer"]
    if answer == right:
        return Mark("correct", body["praise"])
    if kind == "choose":
        return Mark("form" if body.get("gap") else "wrong", body["hint"])
    different = [i for i, (a, b) in enumerate(zip(answer, right, strict=False)) if a != b]
    if len(answer) == len(right) and different == [body["focus"]]:
        return Mark("form", body["hint"])
    return Mark("order", body["order_hint"])


def weight(kind: str, help_used: bool) -> float:
    return WEIGHT[kind] / 2 if help_used else WEIGHT[kind]
