"""Joins the shared plan with each language's own text and builds the courses for the app.

    aditok-courses OUT       writes one file per course and the list of them
    aditok-courses --check   only says what is wrong

`courses/plan.txt` says in English what every course teaches. `courses/xx.txt` says the same in one
language, in the same order. English has no other language to be taught in, so it is taught once in
each of the others: there the meaning comes from that language's file.
"""

import json
import re
import sys
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
from typing import Any

from aditok.config import ROOT
from aditok.content import check, courses, packed, small
from aditok.course import Part, Tongue, build_unit, items_of, more_lessons, split
from aditok.readings import readings

FOLDER = ROOT / "courses"
LEVELS = ("Pre-A1", "A1", "A2", "B1", "B2", "C1", "C2")
LANGUAGES: dict[str, tuple[str, str]] = {  # name in English, name of its own
    "en": ("English", "English"),
    "de": ("German", "Deutsch"),
    "fr": ("French", "Français"),
    "es": ("Spanish", "Español"),
    "cs": ("Czech", "Čeština"),
    "it": ("Italian", "Italiano"),
    "pt": ("Portuguese", "Português"),
    "nl": ("Dutch", "Nederlands"),
    "ja": ("Japanese", "日本語"),
    "ko": ("Korean", "한국어"),
    "zh": ("Mandarin Chinese", "中文"),
    "ar": ("Arabic", "العربية"),
    "ru": ("Russian", "Русский"),
    "tr": ("Turkish", "Türkçe"),
    "hi": ("Hindi", "हिन्दी"),
    "sw": ("Swahili", "Kiswahili"),
}
ARTICLES: dict[str, tuple[str, ...]] = {
    "de": ("der", "die", "das"),
    "fr": ("le", "la"),
    "es": ("el", "la"),
    "pt": ("o", "a"),
    "it": ("il", "la", "lo"),
    "nl": ("de", "het"),
}
WITHOUT_SPACES = {"ja", "zh"}


def tongue(code: str) -> Tongue:
    return Tongue(
        LANGUAGES[code][0],
        ARTICLES.get(code, ()),
        "" if code in WITHOUT_SPACES else " ",
        readings(code),
    )


def lines(path: Path) -> list[tuple[int, str, str]]:
    found = []
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if line.strip() and not line.startswith("#"):
            kind, _, rest = line.partition(" ")
            found.append((number, kind, rest.strip()))
    return found


def read_plan() -> list[Part]:
    units: list[Part] = []
    level = ""
    questions: list[Part] = []
    for number, kind, rest in lines(FOLDER / "plan.txt"):
        f = split(rest)
        try:
            if kind == "level":
                level = f[0]
            elif kind == "unit":
                units.append(
                    {"level": level, "key": f[0], "title": f[1], "words": [], "says": []}
                    | {"read": None, "hear": None}
                )
            elif kind == "w":
                for word in split(rest, ";"):
                    picture, _, english = word.partition(" ")
                    if picture.isascii():
                        picture, english = "", word
                    units[-1]["words"].append((picture, english))
            elif kind == "s":
                units[-1]["says"].append(rest)
            elif kind in ("r", "h"):
                questions = []
                units[-1]["read" if kind == "r" else "hear"] = {
                    "title": f[0],
                    "text": f[1],
                    "questions": questions,
                }
            elif kind == "q":
                questions.append({"ask": f[0], "right": f[1], "wrong": split(f[2], ",")})
            elif kind == "t":
                units[-1]["write"] = rest
            elif kind == "x":
                units[-1]["scene"] = rest
            else:
                raise ValueError(f"unknown line kind {kind!r}")
        except (ValueError, IndexError) as error:
            raise ValueError(f"plan.txt, line {number}: {error}") from error
    return units


def english_text(text: str) -> str:
    """In the English course nobody can speak "English and a little English"."""
    return text.replace("English and a little {L}", "Spanish and a little English")


def read_language(code: str) -> dict[str, Part]:
    """What one language's file says. English takes its sentences and texts from the plan."""
    units: dict[str, Part] = {}
    unit: Part = {}
    plan = {p["key"]: p for p in read_plan()} if code == "en" else {}
    for number, kind, rest in lines(FOLDER / f"{code}.txt"):
        f = split(rest)
        try:
            if kind == "u":
                unit = units[f[0]] = {"title": f[1], "text": f[2], "words": [], "says": []}
                planned = plan.get(f[0], {})
                for name in ("read", "hear"):
                    if planned.get(name):
                        unit[name[0]] = english_text(planned[name]["text"])
            elif kind == "w":
                for word in split(rest, ";"):
                    one, _, plural = word.partition("/")
                    unit["words"].append((one.strip(), plural.strip()))
            elif kind == "s":
                if plan:
                    f = [planned["says"][len(unit["says"])], *f]
                wrong = split(f[2].replace("、", ","), ",")
                unit["says"].append((f[0], f[1], wrong, f[3]))
            elif kind == "m":
                units.setdefault("", {})[f[0]] = f[1]
            elif kind in ("r", "h", "o", "c"):
                unit[kind] = rest
            elif kind == "letters":
                signs = [split(x, "=") for x in split(f[2], ";")]
                unit.setdefault("letters", []).append((f[0], f[1], signs))
            else:
                raise ValueError(f"unknown line kind {kind!r}")
        except (ValueError, IndexError) as error:
            raise ValueError(f"{code}.txt, line {number}: {error}") from error
    return units


def joined(plan: Part, own: Part, code: str, base: Part | None) -> Part:
    """One unit in the form that aditok.course builds from. `base` gives the meanings."""
    how, key = tongue(code), plan["key"]
    counts = {"words": len(plan["words"]), "says": len(plan["says"])}
    for part, count in counts.items():
        for name, unit in ((code, own), ("the base", base)):
            if unit and len(unit[part]) != count:
                raise ValueError(f"{code}/{key}: {name} has {len(unit[part])} {part}, not {count}")
    name = LANGUAGES[code][0]
    say_in = (lambda n: whole_of(base["says"][n][0])) if base else (lambda n: plan["says"][n])

    def text(kind: str, line: str) -> Part | None:
        if not plan[kind] or line not in own:
            return None
        fill = json.loads(json.dumps(plan[kind]).replace("{L}", name))
        meaning = fill["text"]
        if base:  # that text names the language of its own course, so it does not fit here
            meaning = None if "{L}" in plan[kind]["text"] else base.get(line)
            fill = json.loads(
                json.dumps(fill).replace('"Polish", "English"', '"Polish", "Spanish"')
            )
        return {**fill, "meaning": meaning, "text": own[line]}

    return {
        "level": plan["level"],
        "key": key,
        "title": plan["title"],
        "example": how.gap.join(own["says"][0][0].split()),
        "grammar": {"key": f"grammar-{key}", "title": own["title"], "text": own["text"]},
        "words": [
            {"key": f"{key}-{n}", "picture": picture, "target": word, "plural": plural}
            | {"meaning": base["words"][n][0] if base else english}
            | how.readings(word)
            for n, ((picture, english), (word, plural)) in enumerate(
                zip(plan["words"], own["words"], strict=True)
            )
        ],
        "says": [
            {"key": f"{key}-{n}", "target": said, "meaning": say_in(n), "focus": focus}
            | {"wrong": wrong, "hint": hint}
            for n, (said, focus, wrong, hint) in enumerate(own["says"])
        ],
        "read": text("read", "r"),
        "hear": text("hear", "h"),
        "write": plan.get("write"),
        "scene": plan.get("scene"),
    }


def read_more(name: str) -> dict[str, Part]:
    """One file of `courses/more/`, by unit. The plan and the languages share most line kinds.

    level     Pre-A1 to C2, only in the plan
    unit, u   key | title. A key of the main plan adds to that unit, a new one is a unit of its own
    w         plan: title | picture English; ...     language: word/plural; ...
    g         title | text, only in a language: the sentences below it practise this point
    s         as in the main files
    r, h, q   as in the main files, but a unit can have several texts
    t, x, o   as in the main files, only for new units

    English takes its sentences and texts from the plan, as in the main files.
    """
    path, planned = FOLDER / "more" / f"{name}.txt", name.startswith("plan")
    english = read_more("plan") if name == "en" else {}
    units: dict[str, Part] = {}
    unit: Part = {}
    level = ""
    for number, kind, rest in lines(path) if path.exists() else []:
        f = split(rest)
        try:
            if kind == "level":
                level = f[0]
            elif kind in ("unit", "u"):
                unit = {"level": level, "key": f[0], "title": f[1] if len(f) > 1 else ""}
                unit |= {"words": [], "points": [], "says": [], "r": [], "h": []}
                units[f[0]] = unit
                if english:
                    for texts in ("r", "h"):
                        unit[texts] = [text["text"] for text in english[f[0]][texts]]
            elif kind == "w" and planned:
                pairs = [word.partition(" ") for word in split(f[1], ";")]
                unit["words"].append(
                    (
                        f[0],
                        [("", f"{a} {c}".strip()) if a.isascii() else (a, c) for a, _, c in pairs],
                    )
                )
            elif kind == "w":
                pairs = [word.partition("/") for word in split(rest, ";")]
                unit["words"].append([(a.strip(), c.strip()) for a, _, c in pairs])
            elif kind == "g":
                unit["points"].append({"title": f[0], "text": f[1], "from": len(unit["says"])})
            elif kind == "s" and planned:
                unit["says"].append(rest)
            elif kind == "s":
                if english:
                    f = [english[unit["key"]]["says"][len(unit["says"])], *f]
                unit["says"].append((f[0], f[1], split(f[2].replace("、", ","), ","), f[3]))
            elif kind in ("r", "h") and planned:
                unit[kind].append({"title": f[0], "text": f[1], "questions": []})
                questions = unit[kind][-1]["questions"]
            elif kind in ("r", "h"):
                unit[kind].append(rest)
            elif kind == "q":
                questions.append({"ask": f[0], "right": f[1], "wrong": split(f[2], ",")})
            elif kind in ("t", "x", "o"):
                unit[kind] = rest
            else:
                raise ValueError(f"unknown line kind {kind!r}")
        except (ValueError, IndexError, KeyError) as error:
            raise ValueError(f"more/{name}.txt, line {number}: {error}") from error
    return units


def joined_more(plan: Part, own: Part, code: str, base: Part | None = None) -> Part:
    """The deeper part of one unit in the form that aditok.course builds from. `base` gives the
    meanings when the course is not taught in English."""
    how, key = tongue(code), plan["key"]
    counts = {
        "groups of words": (len(plan["words"]), len(own["words"])),
        "sentences": (len(plan["says"]), len(own["says"])),
        "texts": (len(plan["r"]), len(own["r"])),
        "recordings": (len(plan["h"]), len(own["h"])),
    } | {
        f"words in {title!r}": (len(there), len(here))
        for (title, there), here in zip(plan["words"], own["words"], strict=False)
    }
    for what, (there, here) in counts.items():
        if there != here:
            raise ValueError(f"more/{code}/{key}: {here} {what}, not {there}")
    meant = [word for words in base["words"] for word, _ in words] if base else []
    groups, n = [], 0
    for (title, meanings), said in zip(plan["words"], own["words"], strict=True):
        group = []
        for (picture, english), (word, plural) in zip(meanings, said, strict=True):
            if base:
                english = meant[n]
            group.append(
                {"key": f"{key}-m{n}", "picture": picture, "target": word, "plural": plural}
                | {"meaning": english}
                | how.readings(word)
            )
            n += 1
        groups.append({"title": title, "words": group})
    says = [
        {"key": f"{key}-m{i}", "target": said, "meaning": meaning, "focus": focus}
        | {"wrong": wrong, "hint": hint}
        for i, (meaning, (said, focus, wrong, hint)) in enumerate(
            zip(
                [whole_of(said[0]) for said in base["says"]] if base else plan["says"],
                own["says"],
                strict=True,
            )
        )
    ]
    starts = [p["from"] for p in own["points"]] + [len(says)]
    return {
        "key": key,
        "level": plan["level"],
        "title": plan["title"],
        "groups": groups,
        "points": [
            {"key": f"grammar-{key}-m{i}", "title": point["title"], "text": point["text"]}
            | {"says": says[starts[i] : starts[i + 1]]}
            for i, point in enumerate(own["points"])
        ],
        **{
            name: [
                {**text, "text": told} | ({"meaning": base[kind][i]} if base else {})
                for i, (text, told) in enumerate(zip(plan[kind], own[kind], strict=True))
            ]
            for name, kind in (("reads", "r"), ("hears", "h"))
        },
        "write": plan.get("t"),
        "scene": plan.get("x"),
    }


def deepen(
    units: list[Part], items: list[Part], code: str, base: str | None = None, level: str = ""
) -> None:
    """Adds the lessons of `courses/more/` to a course: to its units, or as new ones after them.
    With a `level`, only those of that level."""
    meanings = read_more(base) if base else {}
    own, how = read_more(code), tongue(code)
    planned = read_more("plan")
    unknown = own.keys() - planned.keys()
    if unknown:
        raise ValueError(f"more/{code}.txt: not in the plan: {', '.join(sorted(unknown))}")
    by_key = {unit["key"]: unit for unit in units}
    for key, plan in planned.items():
        if key not in own or (base and key not in meanings) or level not in ("", plan["level"]):
            continue
        if base:  # it stops here if the base lacks a word, a sentence or a text
            joined_more(plan, meanings[key], base)
        part = joined_more(plan, own[key], code, meanings.get(key))
        lessons, teaches = more_lessons(part, how, new=key not in by_key)
        items += teaches
        if key in by_key:
            if by_key[key]["cefr"] != plan["level"]:
                raise ValueError(f"more/plan.txt: there is a unit {key!r} at another level")
            by_key[key]["lessons"] += lessons
            continue
        unit = {
            "key": key,
            "cefr": plan["level"],
            "title": plan["title"],
            "example": how.gap.join(part["points"][0]["says"][0]["target"].split()),
            "writing_task": part["write"],
            "scene": part["scene"],
            "lessons": lessons,
            "culture": None,
        }
        same = [n for n, x in enumerate(units) if x["cefr"] == plan["level"]]
        units.insert(same[-1] + 1 if same else len(units), unit)


EXAM_PARTS = {"language": "Grammar and words", "reading": "Reading", "listening": "Listening"}


def read_mocks(code: str, units: list[Part]) -> list[Part]:
    """The practice exams of a language: `courses/more/mock/xx.txt`. The questions count for the
    reading and listening of the first unit of their level. Words and grammar are asked in
    writing, so they count for reading."""
    path = FOLDER / "more" / "mock" / f"{code}.txt"
    mocks: list[Part] = []
    for number, kind, rest in lines(path) if path.exists() else []:
        f = [x.strip() for x in rest.split("|")]
        try:
            if kind == "exam":
                level, name, *note = f
                item = next(u["key"] for u in units if u["cefr"] == level)
                mocks.append({"key": f"mock-{level}-{len(mocks)}", "cefr": level, "name": name})
                mocks[-1] |= {"note": note[0] if note else "", "parts": [], "tasks": []}
            elif kind == "part":
                part: Part = {"key": f[0], "minutes": int(f[1]), "activities": []}
                part["title"] = EXAM_PARTS[f[0]]
                mocks[-1]["parts"].append(part)
            elif kind in ("r", "h"):
                title, task, text = f
                text = text.replace(" // ", "\n\n")
            elif kind == "q":
                asked, options, right = f
                number_of = len(part["activities"])
                skill = "listening" if part["key"] == "listening" else "reading"
                reads = skill == "reading"
                part["activities"].append(
                    {
                        "key": f"{part['key']}-{number_of}",
                        "kind": "read" if reads else "listen",
                        "skill": skill,
                        "items": [f"{item}-{skill}"],
                        "body": {"prompt": asked, "title": title, "task": task}
                        | {"text" if reads else "speech": text}
                        | {"options": split(options, ";"), "answer": [right]}
                        | {"hint": "Look at the text again.", "praise": "Right."},
                    }
                )
            elif kind in ("write", "speak"):
                mocks[-1]["tasks"].append(
                    {"kind": kind, "title": f[0], "amount": int(f[1]), "text": f[2]}
                )
            else:
                raise ValueError(f"unknown line kind {kind!r}")
        except (ValueError, IndexError, KeyError, StopIteration) as error:
            raise ValueError(f"mock/{code}.txt, line {number}: {error}") from error
    return mocks


def whole_of(sentence: str) -> str:
    """Japanese and Chinese sentences are written with spaces in the files."""
    return re.sub(r"(?<=[^\x00-\u2e7f]) (?=[^\x00-\u2e7f])", "", sentence)


def letters(unit_key: str, own: Part) -> tuple[list[Part], list[Part]]:
    """Lessons for a script the learner cannot read yet, and what they teach."""
    lessons, items = [], []
    for n, (title, text, signs) in enumerate(own.get("letters", [])):
        item = f"letters-{unit_key}-{n}"
        items.append({"key": item, "kind": "letters", "name": title, "cefr": "Pre-A1"})
        activities = []
        for i, (sign, sound) in enumerate(signs):
            others = [signs[(i + step) % len(signs)] for step in (2, 5, 7)]
            for kind, asked, right, wrong in (
                ("sound", sign, sound, [x[1] for x in others]),
                ("sign", sound, sign, [x[0] for x in others]),
            ):
                options = list(dict.fromkeys([right, *wrong]))[:4]
                by = (i * 3 + len(kind)) % len(options)
                activities.append(
                    {
                        "key": f"{kind}-{n}-{i}",
                        "kind": "read" if kind == "sound" else "sign",
                        "skill": "reading",
                        "items": [item],
                        "body": {
                            "prompt": "How does this sound?"
                            if kind == "sound"
                            else f"Which one sounds like: {asked}?",
                            "options": options[by:] + options[:by],
                            "answer": [right],
                            "hint": "Not that one. Look at the list once more: "
                            + ", ".join(f"{a} {b}" for a, b in signs[max(0, i - 1) : i + 2]),
                            "praise": f"Right. {sign} is {sound}.",
                        }
                        | ({"text": sign} if kind == "sound" else {}),
                    }
                )
        activities.sort(key=lambda a: a["kind"] == "sign")
        lessons.append(
            {"key": f"letters-{n}", "title": title, "minutes": max(3, len(signs) // 2)}
            | {"intro": {"title": title, "text": text, "signs": signs}, "activities": activities}
        )
    return lessons, items


def build(code: str, base: str | None = None) -> Part:
    """A whole course: every level in order."""
    own = read_language(code)
    own.pop("", None)
    meanings = read_language(base) if base else {}
    how = tongue(code)
    units, items = [], []
    planned = [p for p in read_plan() if p["key"] in own]
    unknown = own.keys() - {p["key"] for p in planned}
    if unknown:
        raise ValueError(f"{code}.txt: not in the plan: {', '.join(sorted(unknown))}")
    parts = [
        joined(p, own[p["key"]], code, meanings.get(p["key"]))
        for p in planned
        if not base or p["key"] in meanings
    ]
    pictures = Counter(w["picture"] for part in parts for w in part["words"])
    for part in parts:
        built = build_unit(part, pictures, how)
        extra, teaches = letters(part["key"], own[part["key"]])
        built["lessons"] = extra + built["lessons"]
        built["culture"] = own[part["key"]].get("c")
        units.append(built)
        items += teaches + items_of(part)
    deepen(units, items, code, base)
    taught_in = base or "en"
    return {
        "key": f"{code}-from-{taught_in}",
        "language": code,
        "language_name": LANGUAGES[code][0],
        "name": LANGUAGES[code][0],
        "taught_in": taught_in,
        "taught_in_name": LANGUAGES[taught_in][0],
        "articles": list(how.articles),
        "items": items,
        "units": units,
        "mocks": read_mocks(code, units),
    }


def german() -> Part:
    """The hand-made A1 course keeps its lessons and their ids. The other levels go around it."""
    a1, rest = courses()[0], build("de")
    for part in ("units", "items"):  # de.txt has A1 only to give the English course its meanings
        rest[part] = [x for x in rest[part] if x["cefr"] != "A1"]
    deepen(a1["units"], a1["items"], "de", level="A1")
    by_level = sorted([*a1["units"], *rest["units"]], key=lambda u: LEVELS.index(u["cefr"]))
    items = a1["items"] + rest["items"]
    return {**a1, "items": items, "units": by_level, "mocks": rest["mocks"]}


def openings(code: str) -> dict[str, str]:
    own = read_language(code)
    return own.get("", {}) | {
        p["scene"]: own[p["key"]]["o"]
        for p in read_plan()
        if p.get("scene") and "o" in own.get(p["key"], {})
    }


def scenes(code: str, base: str | None = None) -> list[dict[str, str]]:
    """Every scene, with Mara's first words. The English course gets their meaning from `base`."""
    listed = json.loads((ROOT / "content" / "scenes.json").read_text(encoding="utf-8"))["scenes"]
    said = openings(code)
    if code != "de":
        listed = [{**s, "opening": ""} for s in listed]
    more = json.loads((FOLDER / "scenes.json").read_text(encoding="utf-8"))["scenes"]
    own = {s["key"] for s in listed}
    listed = listed + [{**s, "opening": ""} for s in more if s["key"] not in own]
    if code == "en":
        meant = scenes(base) if base else listed
        return [
            {**s, "opening": s["meaning"], "meaning": m["opening"]}
            for s, m in zip(listed, meant, strict=True)
        ]
    return [{**s, "opening": s["opening"] or said.get(s["key"], "")} for s in listed]


def every() -> list[tuple[str, str | None]]:
    present = [code for code in LANGUAGES if (FOLDER / f"{code}.txt").exists()]
    bases = [(code, None) for code in present if code != "en"]
    return bases + [("en", code) for code, _ in bases if "en" in present]


def change(old: Any, new: Any) -> Any:
    """What makes `old` into `new`: 0 for nothing, [value] for another value, and for an object or
    a list of the same shape only the places that change. The app puts it together again."""
    if type(old) is type(new):
        if old == new:
            return 0
        if isinstance(old, dict) and old.keys() == new.keys():
            return {k: c for k in old if (c := change(old[k], new[k])) != 0}
        if isinstance(old, list) and len(old) == len(new):
            pairs = enumerate(zip(old, new, strict=True))
            return {str(n): c for n, (a, b) in pairs if (c := change(a, b)) != 0}
    return [new]


def _made(which: tuple[str, str | None]) -> tuple[dict[str, Any], dict[str, Any], list[str]]:
    """One course, the form it is written in, and what is wrong with it."""
    code, base = which
    try:
        course = german() if code == "de" else build(code, base)
    except ValueError as error:
        return {}, {}, [str(error)]
    wrong = [f"{course['key']}: {p}" for p in check(course)]
    return course, packed(course, scenes(code, base)), wrong


def main() -> None:
    problems: list[str] = []
    first: tuple[str, Any] | None = None
    out = None if sys.argv[1:] == ["--check"] else Path(sys.argv[1])
    listed = []
    with ProcessPoolExecutor() as pool:
        made = list(pool.map(_made, every()))
    for (code, base), (course, written, wrong) in zip(every(), made, strict=True):
        problems += wrong
        if not course:
            continue
        known = {s["key"] for s in written["scenes"]}
        problems += [
            f"{course['key']}/{u['key']}: there is no scene {u['scene']!r}"
            for u in course["units"]
            if u.get("scene") and u["scene"] not in known
        ]
        levels = [x for x in LEVELS if any(u["cefr"] == x for u in course["units"])]
        listed.append(
            {"id": written["id"], "language_code": code, "name": course["name"]}
            | {"own_name": LANGUAGES[code][1], "taught_in": base or "en"}
            | {"taught_in_name": LANGUAGES[base or "en"][0]}
            | {"taught_in_own": LANGUAGES[base or "en"][1]}
            | {"articles": written["articles"], "levels": levels}
            | {"units": len(course["units"]), "file": f"{course['key']}.json"}
        )
        if out:
            whole = json.loads(json.dumps(small(written)))
            # The English courses share their English texts, so all but one hold only what differs.
            if base and first:
                whole = {"like": first[0], "change": change(first[1], whole)}
            elif base:
                first = (f"{course['key']}.json", whole)
            text = json.dumps(whole, ensure_ascii=False, separators=(",", ":"))
            (out / f"{course['key']}.json").write_text(text + "\n", encoding="utf-8")
        print(f"{course['key']}: {len(course['units'])} units, {', '.join(levels)}")
    if out:
        text = json.dumps(listed, ensure_ascii=False, indent=1)
        (out / "courses.json").write_text(text + "\n", encoding="utf-8")
    if problems:
        sys.exit("\n".join(problems))


if __name__ == "__main__":
    main()
