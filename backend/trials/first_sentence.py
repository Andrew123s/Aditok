"""R0 trial 1, language model part: how soon is the tutor's first sentence ready to be spoken?

    uv run python trials/first_sentence.py KEY_FILE [ROUNDS]

Measured from this computer, so it leaves out the learner's network, speech recognition and speech
synthesis. The target for this part is 450 ms. Each turn is sent on its own, without the earlier
ones, so real requests will be longer.
"""

import json
import re
import statistics
import sys
import time
from pathlib import Path

import httpx

MODELS = [
    ("openai/gpt-oss-120b", {"reasoning_effort": "low"}),
    ("openai/gpt-oss-20b", {"reasoning_effort": "low"}),
    ("qwen/qwen3.8-27b", {"reasoning_effort": "none"}),
]
SYSTEM = """You are Mara, a German conversation partner for a beginner (A1).
Reply in very simple German with one or two short sentences and end with one easy question.
React to what the learner said. Do not correct mistakes. Topic: family.
The learner is practising: der words take einen after haben."""
TURNS = [
    "Hallo Mara! Ich habe ein Bruder.",
    "Er heißt Tom. Er wohnt in Berlin.",
    "Ja, ich habe auch eine Schwester. Sie ist acht Jahre alt.",
    "Meine Mutter kommt aus England und meine Vater kommt aus Polen.",
    "Ich spreche Englisch und ein bisschen Deutsch.",
    "Am Wochenende ich besuche meine Oma.",
]


def turn(
    http: httpx.Client, key: str, model: str, options: dict[str, str], said: str
) -> tuple[float, float, str]:
    request = {
        **options,
        "model": model,
        "stream": True,
        "max_tokens": 300,
        "messages": [{"role": "system", "content": SYSTEM}, {"role": "user", "content": said}],
    }
    began, text, sentence = time.monotonic(), "", None
    with http.stream(
        "POST",
        "https://api.groq.com/openai/v1/chat/completions",
        json=request,
        headers={"Authorization": f"Bearer {key}"},
        timeout=30,
    ) as response:
        response.raise_for_status()
        for line in response.iter_lines():
            if not line.startswith("data: {"):
                continue
            choices = json.loads(line[6:])["choices"]
            text += (choices[0]["delta"].get("content") or "") if choices else ""
            if sentence is None and re.search(r"[.!?](\s|$)", text):
                sentence = time.monotonic() - began
    return (sentence or 0) * 1000, (time.monotonic() - began) * 1000, text


def main() -> None:
    key = Path(sys.argv[1]).read_text().strip()
    rounds = int(sys.argv[2]) if len(sys.argv) > 2 else 2
    with httpx.Client() as http:
        for model, options in MODELS:
            first, whole = [], []
            for said in TURNS * rounds:
                a, b, text = turn(http, key, model, options, said)
                first.append(a)
                whole.append(b)
                print(f"  {a:5.0f} ms  {said}  ->  {text}")
                time.sleep(6)  # the free tier allows 10 requests a minute
            print(
                f"{model}: first sentence median {statistics.median(first):.0f} ms, "
                f"slowest {max(first):.0f} ms; whole reply median {statistics.median(whole):.0f} ms"
            )


if __name__ == "__main__":
    main()
