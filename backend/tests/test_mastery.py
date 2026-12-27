from datetime import UTC, datetime, timedelta

import pytest

from aditok.mastery import Evidence, estimate

START = datetime(2027, 1, 1, tzinfo=UTC)


def evidence(day, success=True, weight=0.6, kind="build"):
    return Evidence(success, weight, kind, START + timedelta(days=day))


def test_success_raises_and_failure_lowers():
    one = estimate([evidence(0)])
    two = estimate([evidence(0), evidence(1)])
    slipped = estimate([evidence(0), evidence(1), evidence(2, success=False)])
    assert 0 < one.mastery < two.mastery < 1
    assert slipped.mastery < two.mastery
    assert slipped.confidence > two.confidence


def test_order_of_arrival_does_not_matter():
    events = [evidence(0), evidence(1, success=False), evidence(2)]
    assert estimate(events) == estimate(reversed(events))


def test_mastered_needs_two_kinds_on_three_days():
    many = [evidence(0) for _ in range(12)]
    assert estimate(many).mastery > 0.8
    assert estimate(many).status == "learning"
    varied = [evidence(d % 3, kind=("build", "choose")[d % 2]) for d in range(12)]
    assert estimate(varied).status == "mastered"


def test_no_evidence_is_an_error():
    with pytest.raises(ValueError, match="no evidence"):
        estimate([])
