"""Estimates how well a learning item is known, from its events alone."""

import math
from collections.abc import Iterable
from dataclasses import dataclass
from datetime import datetime

MASTERED_AT = 0.8
STEP = 0.5


@dataclass(frozen=True)
class Evidence:
    success: bool
    weight: float
    source_kind: str
    occurred_at: datetime


@dataclass(frozen=True)
class State:
    mastery: float
    confidence: float
    status: str
    last_seen_at: datetime


def estimate(events: Iterable[Evidence]) -> State:
    """Replays events in time order. Each moves the estimate by an amount set by its weight."""
    ordered = sorted(events, key=lambda e: e.occurred_at)
    if not ordered:
        raise ValueError("no evidence")
    mastery = 0.0
    for event in ordered:
        mastery += STEP * event.weight * ((1.0 if event.success else 0.0) - mastery)
    confidence = 1 - math.exp(-sum(e.weight for e in ordered) / 3)
    good = [e for e in ordered if e.success]
    mastered = (
        mastery >= MASTERED_AT
        and len({e.source_kind for e in good}) >= 2
        and len({e.occurred_at.date() for e in good}) >= 3
    )
    return State(
        mastery, confidence, "mastered" if mastered else "learning", ordered[-1].occurred_at
    )
