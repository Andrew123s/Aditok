"""Turns the plain-text course file into units, lessons and exercises.

Every exercise is built by rule from sentences and words in the file, so an editor writes a
sentence once and it is practised by choosing, building, typing and listening.
"""

import re
from collections import Counter
from typing import Any

ARTICLES = {"der": "der", "die": "die", "das": "das"}
Part = dict[str, Any]


def slug(text: str) -> str:
    for a, b in (("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")):
        text = text.lower().replace(a, b)
    return re.sub(r"[^a-z0-9]+", "-", text).strip("-")


def split(text: str, mark: str = "|") -> list[str]:
    return [part.strip() for part in text.split(mark)]


def parse(source: str) -> list[Part]:
    units: list[Part] = []
    questions: list[Part] = []
    for number, line in enumerate(source.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        kind, _, rest = line.partition(" ")
        f = split(rest)
        try:
            if kind == "unit":
                key, title, example = f
                units.append(
                    {"key": key, "title": title, "example": example}
                    | {"words": [], "says": [], "read": None, "hear": None}
                )
                continue
            unit = units[-1]
            if kind == "grammar":
                unit["grammar"] = {"key": f[0], "title": f[1], "text": f[2]}
            elif kind == "word":
                picture, german, plural, english = f
                unit["words"].append(
                    {"picture": picture, "german": german, "plural": plural, "english": english}
                )
            elif kind == "say":
                german, english = split(f[0], "=")
                unit["says"].append(
                    {"german": german, "english": english, "focus": f[1]}
                    | {"wrong": split(f[2], ","), "hint": f[3]}
                )
            elif kind in ("read", "hear"):
                questions = []
                unit[kind] = {"title": f[0], "text": f[1], "questions": questions}
            elif kind == "ask":
                questions.append({"ask": f[0], "right": f[1], "wrong": split(f[2], ",")})
            elif kind == "write":
                unit["write"] = f[0]
            elif kind == "scene":
                unit["scene"] = f[0]
            else:
                raise ValueError(f"unknown line kind {kind!r}")
        except (ValueError, IndexError) as error:
            raise ValueError(f"line {number}: {error}") from error
    return units


def turned(options: list[str], by: int) -> list[str]:
    """The same options in a fixed but varied order, so the right one is not always first."""
    by %= len(options)
    return options[by:] + options[:by]


def gap(sentence: str, focus: str, wrong: str) -> dict[str, str]:
    """Leaves open the part of the word that the wrong form got wrong."""
    start = re.search(rf"\b{re.escape(focus)}\b", sentence)
    if not start:
        raise ValueError(f"{focus!r} is not in {sentence!r}")
    same = 0
    while same < min(len(focus), len(wrong)) and focus[same] == wrong[same]:
        same += 1
    if same < 2 or same == len(focus):
        same = 0
    return {
        "before": sentence[: start.start() + same],
        "missing": focus[same:],
        "after": sentence[start.end() :],
    }


def tiles(answer: list[str], extra: str) -> list[str]:
    mixed = sorted([*answer, extra], key=lambda w: (len(w) * 7 + ord(w[-1])) % 11)
    while mixed[: len(answer)] == answer:
        mixed = turned(mixed, 1)
    return mixed


def choose(say: Part, items: list[str], n: int) -> Part:
    hole = re.split(rf"\b{re.escape(say['focus'])}\b", say["german"], maxsplit=1)
    return {
        "key": f"choose-{slug(say['german'])}",
        "kind": "choose",
        "skill": "grammar",
        "items": items,
        "body": {
            "prompt": say["english"],
            "before": hole[0],
            "after": hole[1],
            "options": turned([say["focus"], *say["wrong"]], n),
            "answer": [say["focus"]],
            "hint": say["hint"],
            "praise": "Right.",
            "gap": gap(say["german"], say["focus"], say["wrong"][0]),
        },
    }


def produce(kind: str, say: Part, items: list[str]) -> Part:
    """Building a sentence from words, or typing it."""
    end = say["german"][-1]
    answer = say["german"][:-1].split()
    plain = [re.sub(r"\W", "", word) for word in answer]
    body: Part = {
        "prompt": say["english"],
        "answer": answer if kind == "build" else [say["german"]],
        "focus": plain.index(say["focus"]),
        "hint": say["hint"],
        "praise": "Right.",
        "gap": gap(say["german"], say["focus"], say["wrong"][0]),
    }
    if kind == "build":
        body |= {
            "tiles": tiles(answer, say["wrong"][0]),
            "end": end,
            "order_hint": f"Not quite. The sentence starts with {answer[0]}.",
        }
    return {
        "key": f"{kind}-{slug(say['german'])}",
        "kind": kind,
        "skill": "writing",
        "items": items,
        "body": body,
    }


def dictate(say: Part, items: list[str]) -> Part:
    return {
        "key": f"dictate-{slug(say['german'])}",
        "kind": "dictate",
        "skill": "listening",
        "items": items,
        "body": {
            "prompt": "Write what you hear.",
            "speech": say["german"],
            "answer": [say["german"]],
            "hint": "Listen once more, slowly if you like.",
            "praise": f"Right. It means: {say['english']}",
        },
    }


def ask(kind: str, text: Part, question: Part, item: str, n: int) -> Part:
    read = kind == "read"
    return {
        "key": f"{kind}-{slug(question['ask'])}",
        "kind": kind,
        "skill": "reading" if read else "listening",
        "items": [item],
        "body": {
            "prompt": question["ask"],
            "title": text["title"],
            ("text" if read else "speech"): text["text"],
            "options": turned([question["right"], *question["wrong"]], n),
            "answer": [question["right"]],
            "hint": "Not that one. Look at the text again."
            if read
            else "Not that one. Listen once more.",
            "praise": "Right.",
        },
    }


def word_exercises(words: list[Part], n: int, unique: set[str]) -> list[Part]:
    """A few ways to meet one word. Which ones depends on the word."""
    word = words[n]
    others = [words[(n + step) % len(words)] for step in (4, 9)]
    item = [f"word-{slug(word['german'])}"]
    found = []
    base: Part = {"skill": "vocabulary", "items": item}
    if word["picture"] in unique and n % 3 != 1:
        found.append(
            {
                "key": f"picture-{slug(word['german'])}",
                "kind": "picture",
                "body": {
                    "prompt": f"Which one is it: {word['english']}?",
                    "picture": word["picture"],
                    "options": turned([word["german"], *(w["german"] for w in others)], n),
                    "answer": [word["german"]],
                    "hint": f"That is something else. Think of {word['english']}.",
                    "praise": f"Right. {word['german']} is {word['english']}.",
                },
            }
            | base
        )
    else:
        found.append(
            {
                "key": f"hear-{slug(word['german'])}",
                "kind": "hear",
                "body": {
                    "prompt": "What does the word you hear mean?",
                    "speech": word["german"],
                    "options": turned([word["english"], *(w["english"] for w in others)], n),
                    "answer": [word["english"]],
                    "hint": "Not that one. Listen again.",
                    "praise": f"Right. You heard {word['german']}.",
                },
            }
            | base
        )
    article, _, noun = word["german"].partition(" ")
    if article in ARTICLES and noun and n % 2 == 0 and word["english"] != "parents":
        found.append(
            {
                "key": f"article-{slug(noun)}",
                "kind": "choose",
                "body": {
                    "prompt": f"the {word['english']}",
                    "before": "",
                    "after": f" {noun}",
                    "options": ["der", "die", "das"],
                    "answer": [article],
                    "hint": f"{noun} takes another word for the. Learn it together with the noun.",
                    "praise": f"Right: {word['german']}.",
                },
            }
            | base
        )
    return found


def build_unit(unit: Part, pictures: Counter[str]) -> Part:
    says, grammar = unit["says"], unit["grammar"]
    point = [grammar["key"]]
    unique = {p for p, count in pictures.items() if count == 1}
    words = unit["words"]
    first, last = says[:4], says[4:]
    meet = [x for n in range(len(words)) for x in word_exercises(words, n, unique)]
    half = len(meet) // 2
    shown = len(words) // 2 + 1
    listening, reading = f"{unit['key']}-listening", f"{unit['key']}-reading"
    lessons = [
        ("words-1", "New words", {"words": words[:shown]}, meet[:half]),
        ("words-2", "More new words", {"words": words[shown:]}, meet[half:]),
        (
            "grammar",
            grammar["title"],
            {"title": grammar["title"], "text": grammar["text"]},
            [choose(s, point, n) for n, s in enumerate(says)]
            + [produce("build", s, point) for s in first],
        ),
        (
            "say",
            "Say it yourself",
            {},
            [produce("build", s, point) for s in last] + [produce("type", s, point) for s in first],
        ),
        (
            "listen",
            f"Listen: {unit['hear']['title']}",
            {},
            [
                ask("listen", unit["hear"], q, listening, n)
                for n, q in enumerate(unit["hear"]["questions"])
            ]
            + [dictate(s, [listening]) for s in says[::2]],
        ),
        (
            "read",
            f"Read: {unit['read']['title']}",
            {},
            [
                ask("read", unit["read"], q, reading, n + 1)
                for n, q in enumerate(unit["read"]["questions"])
            ]
            + [produce("type", s, point) for s in last],
        ),
    ]
    return {
        "key": unit["key"],
        "cefr": "A1",
        "title": unit["title"],
        "example": unit["example"],
        "writing_task": unit["write"],
        "scene": unit["scene"],
        "lessons": [
            {
                "key": key,
                "title": title,
                "intro": intro,
                "minutes": max(3, round(len(activities) * 0.5)),
                "activities": activities,
            }
            for key, title, intro, activities in lessons
        ],
    }


def extend(course: Part, source: str) -> Part:
    """Adds the text file's lessons to the hand-written course. Shared units are joined."""
    parsed = parse(source)
    pictures = Counter(w["picture"] for unit in parsed for w in unit["words"])
    written = {unit["key"]: unit for unit in course["units"]}
    items = {item["key"]: item for item in course["items"]}
    units = []
    for unit in parsed:
        built = build_unit(unit, pictures)
        built["lessons"] = written.get(unit["key"], {"lessons": []})["lessons"] + built["lessons"]
        units.append(built)
        new: list[tuple[str, str, str, Part]] = [
            (unit["grammar"]["key"], "grammar", unit["grammar"]["title"], {})
        ]
        new += [(f"word-{slug(w['german'])}", "word", w["german"], w) for w in unit["words"]]
        new += [
            (f"{unit['key']}-{skill}", "can_do", f"{skill.capitalize()}: {unit['title']}", {})
            for skill in ("listening", "reading")
        ]
        for key, kind, name, detail in new:
            items[key] = {"key": key, "kind": kind, "name": name, "cefr": "A1"} | {
                "detail": detail and {**detail, "unit": unit["title"]}
            }
    return {**course, "items": list(items.values()), "units": units}
