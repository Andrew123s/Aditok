"""Turns the plain-text course file into units, lessons and exercises.

Every exercise is built by rule from sentences and words in the file, so an editor writes a
sentence once and it is practised by choosing, building, typing and listening.
"""

import re
import unicodedata
from collections import Counter
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

Part = dict[str, Any]
Readings = Callable[[str], Part]


@dataclass(frozen=True)
class Tongue:
    """What differs between languages when exercises are built."""

    name: str = "German"
    articles: tuple[str, ...] = ("der", "die", "das")
    # Between the words of a sentence. Japanese and Chinese have nothing there.
    gap: str = " "
    # How a word or sentence is spoken, in letters a beginner can read.
    readings: Readings = field(default=lambda text: {})


GERMAN = Tongue()


def bare(word: str) -> str:
    """The word without punctuation around it."""
    marks = [n for n, c in enumerate(word) if unicodedata.category(c)[0] not in "PS"]
    return word[marks[0] : marks[-1] + 1] if marks else ""


def place(words: list[str], focus: str) -> int:
    """Which word holds the focus: the word itself, or a part of it as in j'habite."""
    for n, word in enumerate(words):
        if bare(word) == focus:
            return n
    for n, word in enumerate(words):
        if focus in re.split(r"[-'’]", bare(word)) or bare(word).startswith(focus + "'"):
            return n
    raise ValueError(f"{focus!r} is not in {' '.join(words)!r}")


def holes(say: Part, how: Tongue) -> tuple[str, str]:
    """The sentence before and after its focus."""
    words = say["target"].split()
    n = place(words, say["focus"])
    before, after = words[n].split(say["focus"], 1)
    return (
        how.gap.join([*words[:n], ""]) + before,
        after + how.gap.join(["", *words[n + 1 :]]),
    )


def whole(sentence: str, how: Tongue) -> str:
    return how.gap.join(sentence.split())


def spelled(sentence: str, how: Tongue) -> str:
    """The sentence in Latin letters, for a script a keyboard may not have. Mostly empty."""
    return str(how.readings(sentence).get("latin") or "")


def slug(text: str) -> str:
    for a, b in (("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")):
        text = text.lower().replace(a, b)
    return re.sub(r"[^a-z0-9]+", "-", text).strip("-")


def key_of(thing: Part) -> str:
    """Its own key, or one made from the German words."""
    return str(thing.get("key") or slug(thing["target"]))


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
                picture, target, plural, meaning = f
                unit["words"].append(
                    {"picture": picture, "target": target, "plural": plural, "meaning": meaning}
                )
            elif kind == "say":
                target, meaning = split(f[0], "=")
                unit["says"].append(
                    {"target": target, "meaning": meaning, "focus": f[1]}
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


def gap(say: Part, how: Tongue) -> dict[str, str]:
    """Leaves open the part of the word that the wrong form got wrong."""
    before, after = holes(say, how)
    focus, wrong = say["focus"], say["wrong"][0]
    same = 0
    while same < min(len(focus), len(wrong)) and focus[same] == wrong[same]:
        same += 1
    # Letters that belong together, such as a consonant with its vowel sign, are not split.
    if same < 2 or same == len(focus) or unicodedata.category(focus[same])[0] == "M":
        same = 0
    return {
        "before": before + focus[:same],
        "missing": focus[same:],
        "after": after,
    }


def tiles(answer: list[str], extra: str) -> list[str]:
    mixed = sorted([*answer, extra], key=lambda w: (len(w) * 7 + ord(w[-1])) % 11)
    while mixed[: len(answer)] == answer:
        mixed = turned(mixed, 1)
    return mixed


def praise(say: Part, how: Tongue) -> str:
    sound = spelled(say["target"], how)
    return f"Right. It sounds like this: {sound}" if sound else "Right."


def choose(say: Part, items: list[str], n: int, how: Tongue) -> Part:
    hole = holes(say, how)
    return {
        "key": f"choose-{key_of(say)}",
        "kind": "choose",
        "skill": "grammar",
        "items": items,
        "body": {
            "prompt": say["meaning"],
            "before": hole[0],
            "after": hole[1],
            "options": turned([say["focus"], *say["wrong"]], n),
            "answer": [say["focus"]],
            "hint": say["hint"],
            "praise": praise(say, how),
            "gap": gap(say, how),
        },
    }


def produce(kind: str, say: Part, items: list[str], how: Tongue) -> Part:
    """Building a sentence from words, or typing it."""
    end = say["target"][-1]
    answer = say["target"][:-1].split()
    n = place(answer, say["focus"])
    body: Part = {
        "prompt": say["meaning"],
        "answer": answer if kind == "build" else [whole(say["target"], how)],
        "focus": n,
        "hint": say["hint"],
        "praise": praise(say, how),
        "gap": gap(say, how),
    }
    if kind == "type" and spelled(say["target"], how):
        body["spelled"] = spelled(say["target"], how)
    if kind == "build":
        body |= {
            "tiles": tiles(answer, bare(answer[n]).replace(say["focus"], say["wrong"][0], 1)),
            "end": end,
            "order_hint": f"Not quite. The sentence starts with {answer[0]}.",
        }
        if not how.gap:
            body["join"] = ""
    return {
        "key": f"{kind}-{key_of(say)}",
        "kind": kind,
        "skill": "writing",
        "items": items,
        "body": body,
    }


def dictate(say: Part, items: list[str], how: Tongue) -> Part:
    return {
        "key": f"dictate-{key_of(say)}",
        "kind": "dictate",
        "skill": "listening",
        "items": items,
        "body": {
            "prompt": "Write what you hear.",
            "speech": whole(say["target"], how),
            "answer": [whole(say["target"], how)],
            "hint": "Listen once more, slowly if you like.",
            "praise": f"Right. It means: {say['meaning']}",
        }
        | ({"spelled": spelled(say["target"], how)} if spelled(say["target"], how) else {}),
    }


def ask(kind: str, text: Part, question: Part, item: str, n: int, how: Tongue) -> Part:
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
            **({"meaning": text["meaning"]} if text.get("meaning") else {}),
            "options": turned([question["right"], *question["wrong"]], n),
            "answer": [question["right"]],
            "hint": "Not that one. Look at the text again."
            if read
            else "Not that one. Listen once more.",
            "praise": "Right.",
        },
    }


def word_exercises(words: list[Part], n: int, unique: set[str], how: Tongue) -> list[Part]:
    """A few ways to meet one word. Which ones depends on the word."""
    word = words[n]
    steps = (4, 9) if len(words) not in (8, 9, 10) else (3, 5)
    others = [words[(n + step) % len(words)] for step in steps]
    item = [f"word-{key_of(word)}"]
    found = []
    base: Part = {"skill": "vocabulary", "items": item}
    if word["picture"] in unique and n % 3 != 1:
        found.append(
            {
                "key": f"picture-{key_of(word)}",
                "kind": "picture",
                "body": {
                    "prompt": f"Which one is it: {word['meaning']}?",
                    "picture": word["picture"],
                    "options": turned([word["target"], *(w["target"] for w in others)], n),
                    "answer": [word["target"]],
                    "hint": f"That is something else. Think of {word['meaning']}.",
                    "praise": f"Right. {word['target']} is {word['meaning']}.",
                },
            }
            | base
        )
    else:
        found.append(
            {
                "key": f"hear-{key_of(word)}",
                "kind": "hear",
                "body": {
                    "prompt": "What does the word you hear mean?",
                    "speech": word["target"],
                    "options": turned([word["meaning"], *(w["meaning"] for w in others)], n),
                    "answer": [word["meaning"]],
                    "hint": "Not that one. Listen again.",
                    "praise": f"Right. You heard {word['target']}.",
                },
            }
            | base
        )
    article, _, noun = word["target"].partition(" ")
    if article in how.articles and noun and n % 2 == 0 and word["meaning"] != "parents":
        found.append(
            {
                "key": f"article-{word.get('key') or slug(noun)}",
                "kind": "choose",
                "body": {
                    "prompt": f"the {word['meaning']}",
                    "before": "",
                    "after": f" {noun}",
                    "options": list(how.articles),
                    "answer": [article],
                    "hint": f"{noun} takes another word for the. Learn it together with the noun.",
                    "praise": f"Right: {word['target']}.",
                },
            }
            | base
        )
    return found


def build_unit(unit: Part, pictures: Counter[str], how: Tongue = GERMAN) -> Part:
    says, grammar = unit["says"], unit["grammar"]
    point = [grammar["key"]]
    unique = {p for p, count in pictures.items() if p and count == 1}
    words = unit["words"]
    first, last = says[:4], says[4:]
    meet = [x for n in range(len(words)) for x in word_exercises(words, n, unique, how)]
    half = len(meet) // 2
    shown = len(words) // 2 + 1
    listening, reading = f"{unit['key']}-listening", f"{unit['key']}-reading"
    lessons: list[tuple[str, str, Part, list[Part]]] = [
        ("words-1", "New words", {"words": words[:shown]}, meet[:half]),
        ("words-2", "More new words", {"words": words[shown:]}, meet[half:]),
        (
            "grammar",
            grammar["title"],
            {"title": grammar["title"], "text": grammar["text"]},
            [choose(s, point, n, how) for n, s in enumerate(says)]
            + [produce("build", s, point, how) for s in first],
        ),
        (
            "say",
            "Say it yourself",
            {},
            [produce("build", s, point, how) for s in last]
            + [produce("type", s, point, how) for s in first],
        ),
    ]
    if unit["hear"]:
        lessons.append(
            (
                "listen",
                f"Listen: {unit['hear']['title']}",
                {},
                [
                    ask("listen", unit["hear"], q, listening, n, how)
                    for n, q in enumerate(unit["hear"]["questions"])
                ]
                + [dictate(s, [listening], how) for s in says[::2]],
            )
        )
    if unit["read"]:
        lessons.append(
            (
                "read",
                f"Read: {unit['read']['title']}",
                {},
                [
                    ask("read", unit["read"], q, reading, n + 1, how)
                    for n, q in enumerate(unit["read"]["questions"])
                ]
                + [produce("type", s, point, how) for s in last],
            )
        )
    return {
        "key": unit["key"],
        "cefr": unit.get("level", "A1"),
        "title": unit["title"],
        "example": unit["example"],
        "writing_task": unit.get("write"),
        "scene": unit.get("scene"),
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


def more_lessons(part: Part, how: Tongue, new: bool) -> tuple[list[Part], list[Part]]:
    """The lessons of a deeper unit, and what they teach: words by theme, every grammar point,
    several texts to read and to hear, and a checkpoint that comes back to all of it."""
    key, level = part["key"], part["level"]
    says = [s for point in part["points"] for s in point["says"]]
    skills = {"listening": f"{key}-listening", "reading": f"{key}-reading"}
    items: list[Part] = [
        {"key": skill, "kind": "can_do", "name": f"{name.capitalize()}: {part['title']}"}
        | {"cefr": level, "detail": {}}
        for name, skill in skills.items()
        if new
    ]
    made: list[tuple[str, str, Part, list[Part]]] = []
    check: list[Part] = []
    for i, group in enumerate(part["groups"]):
        words = group["words"]
        meet = [x for n in range(len(words)) for x in word_exercises(words, n, set(), how)]
        recalled = [recall(words, n, how) for n in range(len(words))]
        made.append((f"more-words-{i}", group["title"], {"words": words}, meet + recalled))
        check += recalled[i % 3 :: 5]
        items += [
            {"key": f"word-{key_of(w)}", "kind": "word", "name": w["target"], "cefr": level}
            | {"detail": {**w, "unit": part["title"]}}
            for w in words
        ]
    for i, point in enumerate(part["points"]):
        item, sentences = [point["key"]], point["says"]
        items.append(
            {"key": point["key"], "kind": "grammar", "name": point["title"], "cefr": level}
            | {"detail": {}}
        )
        half = len(sentences) // 2
        made.append(
            (
                f"more-grammar-{i}",
                point["title"],
                {"title": point["title"], "text": point["text"]},
                [choose(s, item, n, how) for n, s in enumerate(sentences)]
                + [produce("build", s, item, how) for s in sentences[:half]]
                + [produce("type", s, item, how) for s in sentences[half:]],
            )
        )
        check += [produce("type", s, item, how) for s in sentences[:half][:2]]
    for name, kind, texts, title in (
        ("reading", "read", part["reads"], "Read"),
        ("listening", "listen", part["hears"], "Listen"),
    ):
        for i, text in enumerate(texts):
            questions = [
                ask(kind, text, q, skills[name], n + i, how)
                for n, q in enumerate(text["questions"])
            ]
            if kind == "listen":
                questions += [dictate(s, [skills[name]], how) for s in says[i :: len(texts) * 3]]
            made.append((f"more-{kind}-{i}", f"{title}: {text['title']}", {}, questions))
    made.append(("more-check", "Checkpoint", {}, check))
    lessons = [
        {"key": k, "title": title, "intro": intro, "activities": activities}
        | {"minutes": max(3, round(len(activities) * 0.5 + words_in(activities) / 120))}
        for k, title, intro, activities in made
    ]
    return lessons, items


def words_in(activities: list[Part]) -> int:
    """How much there is to read or to hear. Questions about one text share it."""
    texts = {a["body"].get("text") or a["body"].get("speech", "") for a in activities}
    return sum(len(text.split()) for text in texts)


def recall(words: list[Part], n: int, how: Tongue) -> Part:
    """From the meaning back to the word."""
    word = words[n]
    others = [words[(n + step) % len(words)]["target"] for step in (1, 3, 5)]
    return {
        "key": f"recall-{key_of(word)}",
        "kind": "choose",
        "skill": "vocabulary",
        "items": [f"word-{key_of(word)}"],
        "body": {
            "prompt": f"How do you say: {word['meaning']}?",
            "before": "",
            "after": "",
            "options": turned([word["target"], *others], n + 1),
            "answer": [word["target"]],
            "hint": f"That is something else. Think of {word['meaning']}.",
            "praise": f"Right. {word['target']} is {word['meaning']}.",
        },
    }


def items_of(unit: Part) -> list[Part]:
    """What the unit teaches: a grammar point, words, and two skills."""
    new: list[tuple[str, str, str, Part]] = [
        (unit["grammar"]["key"], "grammar", unit["grammar"]["title"], {})
    ]
    new += [(f"word-{key_of(w)}", "word", w["target"], w) for w in unit["words"]]
    new += [
        (f"{unit['key']}-{skill}", "can_do", f"{skill.capitalize()}: {unit['title']}", {})
        for skill in ("listening", "reading")
    ]
    return [
        {"key": key, "kind": kind, "name": name, "cefr": unit.get("level", "A1")}
        | {"detail": detail and {**detail, "unit": unit["title"]}}
        for key, kind, name, detail in new
    ]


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
        items |= {item["key"]: item for item in items_of(unit)}
    return {**course, "items": list(items.values()), "units": units}
