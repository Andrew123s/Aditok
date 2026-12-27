"""Marks answers by rules. No AI is involved."""

import re
from dataclasses import dataclass
from typing import Any, Literal

Outcome = Literal["correct", "form", "order", "wrong"]

# How much one answer proves, by kind of activity. Starting values from the learning engine plan.
WEIGHT = {
    "choose": 0.3,
    "hear": 0.3,
    "picture": 0.3,
    "read": 0.3,
    "listen": 0.3,
    "build": 0.6,
    "dictate": 0.6,
    "type": 0.6,
}
TYPED = {"type", "dictate"}


@dataclass(frozen=True)
class Mark:
    outcome: Outcome
    message: str

    @property
    def correct(self) -> bool:
        return self.outcome == "correct"


def plain(text: str) -> list[str]:
    """Words only, so punctuation, capitals and keyboards without umlauts cost nothing."""
    text = text.lower()
    for a, b in (("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")):
        text = text.replace(a, b)
    return re.findall(r"\w+", text)


def mark(kind: str, body: dict[str, Any], answer: list[str]) -> Mark:
    right: list[str] = body["answer"]
    if answer == right:
        return Mark("correct", body["praise"])
    if kind in TYPED:
        return mark_typed(body, " ".join(answer), right[0])
    if kind != "build":
        return Mark("form" if body.get("gap") else "wrong", body["hint"])
    different = [i for i, (a, b) in enumerate(zip(answer, right, strict=False)) if a != b]
    if len(answer) == len(right) and different == [body["focus"]]:
        return Mark("form", body["hint"])
    return Mark("order", body["order_hint"])


def mark_typed(body: dict[str, Any], answer: str, right: str) -> Mark:
    given, wanted = plain(answer), plain(right)
    if given == wanted:
        shown = "" if answer.strip(" .?!") == right.strip(" .?!") else f" It is written: {right}"
        return Mark("correct", body["praise"] + shown)
    different = [i for i, (a, b) in enumerate(zip(given, wanted, strict=False)) if a != b]
    if len(given) == len(wanted) and len(different) == 1:
        place = different[0]
        if place == body.get("focus"):
            return Mark("form", body["hint"])
        # A word such as "geht's" counts as two, so the place can lie behind the last typed word.
        typed = answer.split()
        word = typed[min(place, len(typed) - 1)]
        return Mark("wrong", f"Almost. Look at word {place + 1} again: {word}")
    if sorted(given) == sorted(wanted):
        return Mark("order", f"All the words are right. Start with {right.split()[0]}.")
    return Mark("wrong", f"Not yet. The sentence has {len(wanted)} words. {body['hint']}")


def weight(kind: str, help_used: bool) -> float:
    return WEIGHT[kind] / 2 if help_used else WEIGHT[kind]
