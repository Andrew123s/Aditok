"""R0 trial 3: how often is a shown correction right?

Asks each model to correct learner sentences that researchers have already corrected, through the
same gateway the app uses, then compares the two sets of edits word by word.

    uv run python trials/corrections.py CORPUS KEY_FILE OUT_FOLDER

CORPUS is a tab-separated file: text id, learner sentence, corrected sentence. The trial was run on
the MERLIN part of the Falko-MERLIN GEC corpus (CC BY-SA 4.0), which is not kept in this repository:
https://github.com/adrianeboyd/boyd-wnut2018
"""

import json
import random
import re
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from difflib import SequenceMatcher
from itertools import combinations
from pathlib import Path
from typing import Any

import httpx

from aditok.ai_gateway import AiUnavailable, Gateway
from aditok.config import ProviderConfig, get_settings
from aditok.db import open_pool

WITH_ERRORS, WITHOUT_ERRORS, BATCH = 300, 200, 10
PROMPT_VERSION = "correct-v1"
PROMPT = """You check German sentences written by learners.
For each sentence, return it with only its definite mistakes in spelling, grammar and word choice \
corrected.
Change as few words as possible. Never improve style, never rephrase, never change the meaning.
If a sentence is acceptable German, return it exactly as it is. Most teachers must agree that what \
you change is wrong.
Keep the spaces between words and punctuation as they are.
Set sure to false if another reading would make the sentence correct, or if you are guessing what \
the learner meant."""
SCHEMA = {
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
# Name, model, dollars per million tokens in and out, settings.
MODELS = [
    ("120b", "openai/gpt-oss-120b", 0.15, 0.60, {"reasoning_effort": "low"}),
    ("20b", "openai/gpt-oss-20b", 0.075, 0.30, {"reasoning_effort": "low"}),
    ("qwen", "qwen/qwen3.8-27b", 0.80, 4.00, {"reasoning_effort": "none"}),
]

Edit = tuple[int, int, str]


def words(sentence: str) -> list[str]:
    """Words only: spacing and punctuation are not what this trial is about.

    Swiss "ss" for "ß" is not a mistake, and neither is the case of the first word, because many
    of the sentences are cut from the middle of a longer one.
    """
    found = re.findall(r"\w+(?:[-'/]\w+)*", sentence.replace("ß", "ss"))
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


def sample(corpus: Path) -> list[tuple[str, str]]:
    seen: dict[str, str] = {}
    for line in corpus.read_text().rstrip("\n").split("\n"):
        _, learner, *corrected = line.split("\t")
        if corrected and 4 <= len(learner.split()) <= 18:
            seen.setdefault(learner, corrected[0])
    wrong = [p for p in seen.items() if edits(*p)]
    right = [p for p in seen.items() if p[0] == p[1]]
    pick = random.Random(7)  # noqa: S311 - the same sample every time
    chosen = pick.sample(wrong, WITH_ERRORS) + pick.sample(right, WITHOUT_ERRORS)
    pick.shuffle(chosen)
    return chosen


def ask(gateway: Gateway, name: str, pairs: list[tuple[str, str]], out: Path) -> dict[int, Any]:
    file = out / f"{name}.json"
    done: dict[int, Any] = {}
    if file.exists():
        done = {int(k): v for k, v in json.loads(file.read_text()).items()}
    for start in range(0, len(pairs), BATCH):
        ids = range(start, min(start + BATCH, len(pairs)))
        if all(i in done for i in ids):
            continue
        listed = "\n".join(f"{i}: {pairs[i][0]}" for i in ids)
        messages = [{"role": "system", "content": PROMPT}, {"role": "user", "content": listed}]
        for _ in range(3):
            began = time.monotonic()
            try:
                reply = gateway.chat(
                    "correction-trial", PROMPT_VERSION, messages, schema=SCHEMA, max_tokens=3000
                )
            except AiUnavailable:
                time.sleep(30)
                continue
            done |= {s["id"]: s for s in reply.data["sentences"] if s["id"] in ids}
            file.write_text(json.dumps(done, ensure_ascii=False, indent=1))
            # The free tier allows 8,000 tokens a minute.
            time.sleep(max(0, 16 - (time.monotonic() - began)))
            break
    return done


def score(label: str, pairs: list[tuple[str, str]], shown: dict[int, set[Edit]]) -> None:
    gold = {i: edits(*pairs[i]) for i in shown}
    total = sum(map(len, shown.values()))
    right = sum(len(shown[i] & gold[i]) for i in shown)
    wrong_ones = [i for i in shown if gold[i]]
    clean = [i for i in shown if pairs[i][0] == pairs[i][1]]
    found = sum(len(gold[i]) for i in wrong_ones)
    alarms = sum(bool(shown[i]) for i in clean)
    print(
        f"{label:24} shown {total:4}  match researchers {right / max(total, 1):6.1%}"
        f"  errors caught {right / max(found, 1):6.1%}"
        f"  correct sentences changed {alarms / max(len(clean), 1):6.1%}  answered {len(shown)}"
    )


def main() -> None:
    corpus, key_file, out = map(Path, sys.argv[1:4])
    out.mkdir(parents=True, exist_ok=True)
    pairs = sample(corpus)
    (out / "pairs.json").write_text(json.dumps(pairs, ensure_ascii=False, indent=1))
    key = key_file.read_text().strip()
    pool = open_pool(get_settings().database_url)
    answers: dict[str, dict[int, Any]] = {}
    with httpx.Client() as http, ThreadPoolExecutor() as threads:
        jobs = {}
        for name, model, price_in, price_out, options in MODELS:
            provider = ProviderConfig(
                name=f"groq-{name}",
                base_url="https://api.groq.com/openai/v1",
                api_key=key,
                model=model,
                price_in=price_in,
                price_out=price_out,
                timeout_s=60,
                options=options,
            )
            jobs[name] = threads.submit(ask, Gateway([provider], pool, http), name, pairs, out)
        answers = {name: job.result() for name, job in jobs.items()}
    pool.close()

    every = {
        name: {i: edits(pairs[i][0], s["corrected"]) for i, s in found.items()}
        for name, found in answers.items()
    }
    for name, found in every.items():
        score(name, pairs, found)
        sure = {i: e if answers[name][i]["sure"] else set() for i, e in found.items()}
        score(f"{name}, sure", pairs, sure)
    for size in (2, 3):
        for group in combinations(every, size):
            common = set.intersection(*(set(every[n]) for n in group))
            agreed = {i: set.intersection(*(every[n][i] for n in group)) for i in common}
            score(" + ".join(group) + " agree", pairs, agreed)


if __name__ == "__main__":
    main()
