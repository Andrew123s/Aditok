"""Finds mistakes in German sentences, and shows as fact only what three models agree on.

In our trial one model alone was right too rarely to be shown as fact. The same change made by
three different models matched the researchers far more often.
"""

import re
from difflib import SequenceMatcher
from itertools import combinations
from os.path import commonprefix
from typing import Any

from aditok.ai_gateway import AiUnavailable, Gateway

VERSION = "correct-v1"
PROMPT = """You check German sentences written by learners.
For each sentence, return it with only its definite mistakes in spelling, grammar and word choice \
corrected.
Change as few words as possible. Never improve style, never rephrase, never change the meaning.
If a sentence is acceptable German, return it exactly as it is. Most teachers must agree that what \
you change is wrong.
Keep the spaces between words and punctuation as they are.
Set sure to false if another reading would make the sentence correct, or if you are guessing what \
the learner meant."""
SCHEMA: dict[str, Any] = {
    "type": "object",
    "additionalProperties": False,
    "required": ["sentences"],
    "properties": {
        "sentences": {
            "type": "array",
            "items": {
                "type": "object",
                "additionalProperties": False,
                "required": ["id", "corrected", "sure"],
                "properties": {
                    "id": {"type": "integer"},
                    "corrected": {"type": "string"},
                    "sure": {"type": "boolean"},
                },
            },
        }
    },
}
AGREE = 3
WORD = re.compile(r"\w+(?:[-'/]\w+)*")

Edit = tuple[int, int, str]


def words(sentence: str) -> list[str]:
    """Words only: spacing and punctuation are not checked.

    Swiss "ss" for "ß" is not a mistake, and neither is the case of the first word."""
    found = WORD.findall(sentence.replace("ß", "ss"))
    return [found[0].lower(), *found[1:]] if found else []


def edits(before: str, after: str) -> set[Edit]:
    a, b = words(before), words(after)
    found: set[Edit] = set()
    for kind, i1, i2, j1, j2 in SequenceMatcher(None, a, b, autojunk=False).get_opcodes():
        if kind == "equal":
            continue
        if i2 - i1 == j2 - j1:
            found |= {(i, i + 1, b[j]) for i, j in zip(range(i1, i2), range(j1, j2), strict=True)}
        else:
            found.add((i1, i2, " ".join(b[j1:j2])))
    return found


def sentences(text: str) -> list[str]:
    return [s.strip() for s in re.findall(r"[^.!?\n]+[.!?]*", text) if WORD.search(s)]


def ask(gateway: Gateway, name: str, listed: dict[int, str], patience: float) -> dict[int, str]:
    lines = "\n".join(f"{i}: {sentence}" for i, sentence in listed.items())
    messages = [{"role": "system", "content": PROMPT}, {"role": "user", "content": lines}]
    reply = gateway.chat(
        "correct",
        VERSION,
        messages,
        schema=SCHEMA,
        max_tokens=3000,
        only=name,
        patience=patience,
    )
    return {s["id"]: s["corrected"] for s in reply.data["sentences"] if s["id"] in listed}


def find(
    gateway: Gateway, texts: list[str], doubtful: set[int], patience: float = 0
) -> list[list[dict[str, Any]]] | None:
    """For each sentence, the parts to show: plain text and changed words.

    An empty list means nothing certain was found. None means that too few models could answer,
    so nothing is known. Where only two models make a change, the sentence is added to `doubtful`
    and may be shown as a question, never as a fact. Models are asked one after another, and not
    about sentences that two of them left alone, which saves many of the free requests."""
    left = dict(enumerate(texts))
    made: dict[int, list[set[Edit]]] = {i: [] for i in left}
    # Comparing ignores "ß", so the written form is kept to show it.
    written: dict[str, str] = {}
    asked = 0
    # The last in the list are asked first: the first one is also needed for talking.
    for provider in reversed(gateway.providers):
        if asked == AGREE or not left:
            break
        try:
            answers = ask(gateway, provider.name, left, patience)
        except AiUnavailable:
            continue
        asked += 1
        for sentence in answers.values():
            written |= {w.replace("ß", "ss"): w for w in WORD.findall(sentence) if "ß" in w}
        for i in list(left):
            made[i].append(edits(texts[i], answers[i]) if i in answers else set())
            if asked == 2 and not any(made[i]):
                del left[i]
    if asked < AGREE and any(all(made[i]) for i in left):
        return None
    agreed = {i: set.intersection(*made[i]) for i in left}
    for i in list(left):
        if agreed[i]:
            continue
        # The most changes that any two models share.
        agreed[i] = max((a & b for a, b in combinations(made[i], 2)), key=len, default=set())
        if agreed[i]:
            doubtful.add(i)
        else:
            del left[i]

    def shown(i: int) -> set[Edit]:
        return {
            (start, end, WORD.sub(lambda m: written.get(m[0], m[0]), new))
            for start, end, new in agreed[i]
        }

    return [parts(text, shown(i)) if i in left else [] for i, text in enumerate(texts)]


def parts(sentence: str, changes: set[Edit]) -> list[dict[str, Any]]:
    """The better sentence in pieces. A changed piece also says what was there before."""
    spans = [m.span() for m in WORD.finditer(sentence)]
    out: list[dict[str, Any]] = []
    at = 0
    for start, end, new in sorted(changes):
        begin = spans[start][0] if start < len(spans) else len(sentence.rstrip(" .?!"))
        stop = spans[end - 1][1] if end > start else begin
        was = sentence[begin:stop]
        if was[:1].isupper() and start == 0:
            new = new[:1].upper() + new[1:]
        if begin > at:
            out.append({"text": sentence[at:begin]})
        if not was and new:
            new = f"{new} " if start < len(spans) else f" {new}"
        out.append({"text": new, "was": was})
        at = stop
    if at < len(sentence):
        out.append({"text": sentence[at:]})
    first = min((start for start, _, _ in changes), default=1)
    if first == 0 and not any(start == 0 and end > 0 for start, end, _ in changes):
        # A word was put in front, so the old first word is now inside the sentence.
        out[1]["text"] = out[1]["text"][:1].lower() + out[1]["text"][1:]
    for n, part in enumerate(out):  # a removed word leaves no double space
        if n and not part["text"] and n + 1 < len(out):
            out[n + 1]["text"] = out[n + 1]["text"].lstrip()
    if first == 0:  # a sentence still starts with a capital
        lead = next((p for p in out if p["text"].strip()), None)
        if lead and sentence[:1].isupper():
            lead["text"] = lead["text"][:1].upper() + lead["text"][1:]
    return out


def heard_twice(changes: list[dict[str, Any]], second: str) -> bool:
    """A mistake in speech counts only if a second recogniser also heard the wrong words."""
    known = {w.lower() for w in WORD.findall(second)}
    return all(w.lower() in known for p in changes if p.get("was") for w in WORD.findall(p["was"]))


ARTICLES = {"der", "die", "das", "den", "dem", "des"}
ENDINGS = {"", *"e n r s m t en er es em et st est ern".split()}


def same_family(one: str, other: str) -> bool:
    """Two forms of one word, such as ein and einen, or wohnen and wohnt."""
    a, b = sorted((one.lower(), other.lower()), key=len)
    if {a, b} <= ARTICLES:
        return True
    if b == f"{a}e":  # ich hab for ich habe is normal in speech
        return False
    stem = len(commonprefix([a, b]))
    return stem >= 2 and {a[stem:], b[stem:]} <= ENDINGS


def as_said(repaired: str, literal: str) -> str | None:
    """The sentence with the endings that the literal recogniser heard, if any differ.

    The usual recogniser writes "einen Bruder" for a learner who said "ein Bruder". Only a
    different form of the same word counts, because other differences are mishearings."""
    spans = [m.span() for m in WORD.finditer(repaired)]
    ours, theirs = WORD.findall(repaired), WORD.findall(literal)
    a, b = ([w.replace("ß", "ss").lower() for w in side] for side in (ours, theirs))
    out, changed = repaired, False
    for kind, i1, i2, j1, j2 in reversed(SequenceMatcher(None, a, b, autojunk=False).get_opcodes()):
        if kind != "replace" or i2 - i1 != j2 - j1:
            continue
        for i, j in reversed(list(zip(range(i1, i2), range(j1, j2), strict=True))):
            if same_family(ours[i], theirs[j]):
                heard = theirs[j]
                if ours[i][:1].isupper():
                    heard = heard[:1].upper() + heard[1:]
                out, changed = out[: spans[i][0]] + heard + out[spans[i][1] :], True
    return out if changed else None


def repairs(found: list[dict[str, Any]], repaired: str) -> bool:
    """Whether every correction only restores what the usual recogniser had written."""
    return words("".join(p["text"] for p in found)) == words(repaired)
