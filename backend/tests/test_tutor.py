"""Mara with scripted models. What a model really says is measured in trials, not here."""

import json
import re
from pathlib import Path

import httpx
import psycopg
import pytest
from fastapi.testclient import TestClient

from aditok.config import Settings
from aditok.main import create_app
from aditok.voice import Ears

WAV = b"RIFF0000WAVEfmt "
COMMENTS = ("good", "structure", "vocabulary", "natural", "tone", "next_step")


class Models:
    """Answers like the hosted models do. Tests change what each one thinks."""

    def __init__(self):
        listeners = ("whisper-large-v3-turbo", "whisper-large-v3")
        self.heard = dict.fromkeys(listeners, "Ich habe ein Bruder.")
        talkers = ("openai/gpt-oss-120b", "openai/gpt-oss-20b", "qwen/qwen3.8-27b")
        self.fixes = dict.fromkeys(talkers, lambda s: s.replace("ein Bruder", "einen Bruder"))
        self.down = set()
        self.asked = []

    def __call__(self, request):
        if request.url.path.endswith("/transcriptions"):
            model = re.search(rb'name="model"\r\n\r\n([\w.-]+)', request.read()).group(1).decode()
            if model in self.down:
                return httpx.Response(429, headers={"retry-after": "600"})
            return httpx.Response(200, json={"segments": [{"text": self.heard[model]}]})
        body = json.loads(request.content)
        model, task = body["model"], body["response_format"]["json_schema"]["name"]
        self.asked.append((task, model, body["messages"]))
        if model in self.down:
            return httpx.Response(429, headers={"retry-after": "600"})
        text = str(body["messages"][-1]["content"])
        reply = {
            "talk": {"target": "Schön! Wie heißt er?", "meaning": "Nice! What is his name?"}
            | {"goal_reached": "Tom" in text},
            "correct": {
                "sentences": [
                    {"id": int(n), "corrected": self.fixes[model](s), "sure": True}
                    for n, s in re.findall(r"(\d+): (.*)", text)
                ]
            },
            "explain": {
                "reasons": [
                    {
                        "reason": "After haben, der words take einen.",
                        "point": "Einen, eine or ein after haben",
                    }
                ]
            },
            "help": {"target": "Mein Bruder …", "meaning": "My brother …"},
            "report": {
                "went_well": "You named your brother.",
                "next_step": "Practise einen.",
                "goal_reached": True,
                "words": [{"target": "die Schwester", "meaning": "sister"}],
                "facts": ["Has a brother called Tom"],
            },
            "writing": dict.fromkeys(COMMENTS, "Fine."),
            "review": dict.fromkeys(COMMENTS, True) | {"tone": False},
            "photo": {
                "words": [{"target": "der Hund", "meaning": "dog"}],
                "sentence": "Der Hund ist groß.",
                "sentence_meaning": "The dog is big.",
            },
        }[task]
        message = {"choices": [{"message": {"content": json.dumps(reply)}}]}
        return httpx.Response(200, json=message | {"usage": {}})


@pytest.fixture
def models():
    return Models()


@pytest.fixture
def client(database, models):
    settings = Settings(database_url=database, groq_key="test", _env_file=None)
    http = httpx.Client(transport=httpx.MockTransport(models))
    with TestClient(create_app(settings, http)) as client:
        yield client


@pytest.fixture
def talk(learner):
    body = {"course_id": learner.course, "scene": "family"}
    learner.talk = learner.call("POST", "/conversations", json=body).json()["id"]

    def say(text=None, **more):
        how = {"files": {"sound": ("a.wav", WAV)}} if text is None else {}
        data = ({"spoken_ms": 3000} if text is None else {"text": text}) | more
        return learner.call("POST", f"/conversations/{learner.talk}/turns", data=data, **how)

    return say


def check(learner, turn):
    return learner.call("POST", f"/turns/{turn['turn_id']}/check").json()


def weak(learner):
    found = learner.call("GET", f"/progress?course_id={learner.course}").json()["weak"]
    return [w["name"] for w in found]


def test_a_spoken_mistake_is_corrected_and_reaches_the_learning_record(learner, talk):
    turn = talk().json()
    assert (turn["heard"], turn["target"]) == ("Ich habe ein Bruder.", "Schön! Wie heißt er?")
    found = check(learner, turn)["corrections"]
    assert "".join(p["text"] for p in found[0]["parts"]) == "Ich habe einen Bruder."
    assert not found[0]["doubt"]
    assert [p for p in found[0]["parts"] if "was" in p] == [{"text": "einen", "was": "ein"}]
    assert weak(learner) == ["Einen, eine or ein after haben"]
    # The next conversation is told about it.
    learner.call("POST", f"/turns/{turn['turn_id']}/dispute")
    assert weak(learner) == []


def test_mara_is_told_what_went_wrong_before(learner, talk, models):
    check(learner, talk("Ich habe ein Bruder.").json())
    talk("Er heißt Tom.")
    told = [m for task, _, m in models.asked if task == "talk"][-1][0]["content"]
    assert "Einen, eine or ein after haben" in told


def test_saying_the_corrected_sentence_again(learner, talk, models):
    turn = talk().json()
    check(learner, turn)
    path, sound = f"/turns/{turn['turn_id']}/corrections/0/again", {"sound": ("a.wav", WAV)}
    assert not learner.call("POST", path, files=sound).json()["right"]
    models.heard = dict.fromkeys(models.heard, "Ich habe einen Bruder.")
    assert learner.call("POST", path, files=sound).json()["right"]


def test_corrections_are_written_with_sharp_s(learner, talk, models):
    models.fixes = dict.fromkeys(models.fixes, lambda s: s.replace("heiße", "heißt"))
    (found,) = check(learner, talk("Er heiße Tom.").json())["corrections"]
    assert found["parts"][1] == {"text": "heißt", "was": "heiße"}


@pytest.mark.parametrize("model", ["gpt-oss-120b", "gpt-oss-20b"])
def test_a_change_only_two_models_make_is_shown_as_a_question(learner, talk, models, model):
    models.fixes[f"openai/{model}"] = lambda s: s
    (found,) = check(learner, talk().json())["corrections"]
    assert found["doubt"]


def test_a_change_only_one_model_makes_is_not_shown(learner, talk, models):
    for model in ("openai/gpt-oss-120b", "qwen/qwen3.8-27b"):
        models.fixes[model] = lambda s: s
    assert check(learner, talk().json()) == {"known": True, "corrections": []}


def test_a_third_model_is_not_asked_about_a_sentence_two_left_alone(learner, talk, models):
    models.fixes = dict.fromkeys(models.fixes, lambda s: s)
    check(learner, talk().json())
    assert len([task for task, _, _ in models.asked if task == "correct"]) == 2


def test_too_few_models_means_not_known(learner, talk, models):
    models.down = {"openai/gpt-oss-20b"}
    assert check(learner, talk().json()) == {"known": False, "corrections": []}


def test_a_mistake_only_one_recogniser_heard_is_not_shown(learner, talk, models):
    models.heard["whisper-large-v3"] = "Ich habe einen Bruder."
    assert check(learner, talk().json())["corrections"] == []


def test_an_ending_only_the_literal_ears_heard_is_asked_about(learner, talk, models):
    models.heard["whisper-large-v3-turbo"] = "Ich habe einen Bruder."
    (found,) = check(learner, talk().json())["corrections"]
    assert (found["said"], found["maybe"]) == ("Ich habe ein Bruder.", True)


def test_silence_is_not_a_turn(learner, talk, models):
    models.heard["whisper-large-v3-turbo"] = ""
    assert talk().json() == {"unclear": True}
    learner.call("POST", f"/conversations/{learner.talk}/end")
    assert learner.call("GET", f"/conversations?course_id={learner.course}").json() == []


def test_words_that_only_whisper_heard_were_invented(client, talk, models, monkeypatch):
    monkeypatch.setattr(Ears, "ready", True)
    monkeypatch.setattr(Ears, "hear", lambda self, sound: "")
    client.app.state.tutor.ears = Ears(Path())
    models.heard["whisper-large-v3-turbo"] = "Vielen Dank."
    assert talk().json() == {"unclear": True}


def test_when_groq_is_at_its_limit_the_app_says_so_in_words(learner, talk, models):
    models.down = set(models.fixes)
    reply = talk("Hallo!")
    assert (reply.status_code, reply.json()["code"]) == (503, "mara_unavailable")


def test_the_report_fills_memory_history_and_the_daily_goal(learner, talk):
    talk("Er heißt Tom.", help_used=False)
    report = learner.call("POST", f"/conversations/{learner.talk}/end").json()
    assert report["goal_met"]
    assert report["report"]["words_said"] == 3
    assert report["report"]["words_a_minute"] is None
    course = f"?course_id={learner.course}"
    assert [m["text"] for m in learner.call("GET", f"/memories{course}").json()] == [
        "Has a brother called Tom"
    ]
    scenes = {s["key"]: s["readiness"] for s in learner.call("GET", f"/scenes{course}").json()}
    assert (scenes["family"], scenes["cafe"]) == ("ready", "new")
    progress = learner.call("GET", f"/progress{course}").json()
    assert (progress["xp"], progress["streak"]) == (5, 1)
    assert learner.call("POST", f"/conversations/{learner.talk}/end").json() == report


def test_history_can_be_switched_off(database, learner, talk):
    learner.call("PATCH", "/me", json={"keep_history": False})
    talk("Er heißt Tom.")
    assert learner.call("POST", f"/conversations/{learner.talk}/end").json()["turns"]
    assert learner.call("GET", f"/conversations/{learner.talk}").json()["turns"] == []


def test_help_and_other_learners(learner, talk, new_learner):
    path = f"/conversations/{learner.talk}"
    assert learner.call("POST", f"{path}/help", json={"kind": "starter"}).json()["target"]
    other = new_learner().join()
    assert other.call("POST", f"{path}/help", json={"kind": "starter"}).status_code == 404
    assert other.call("POST", f"{path}/turns", data={"text": "Hallo"}).status_code == 404
    assert other.call("POST", f"{path}/end").status_code == 404


def test_writing_and_photos(learner):
    body = {"course_id": learner.course, "task": "Family", "text": "Ich habe ein Bruder. Er ist 8."}
    feedback = learner.call("POST", "/writings", json=body).json()
    assert len(feedback["corrections"]) == 1
    assert feedback["comments"]["good"] == "Fine."
    assert feedback["comments"]["tone"] == ""  # a second model disagreed
    picture = {"data": {"course_id": learner.course}, "files": {"picture": b"\xff\xd8\xff000"}}
    assert learner.call("POST", "/photos", **picture).json()["words"][0]["target"] == "der Hund"
    picture["files"] = {"picture": b"not a picture"}
    assert learner.call("POST", "/photos", **picture).json()["code"] == "bad_picture"


def test_weak_models_give_no_advice(learner, models):
    models.down = {"openai/gpt-oss-120b"}
    body = {"course_id": learner.course, "task": "Family", "text": "Ich habe ein Bruder."}
    feedback = learner.call("POST", "/writings", json=body).json()
    assert not feedback["known"]
    assert not any(feedback["comments"].values())


def test_no_words_of_the_learner_reach_the_operations_log(database, learner, talk):
    talk("Mein Geheimwort ist Zitrone.")
    with psycopg.connect(database) as conn:
        assert "Zitrone" not in str(conn.execute("select * from ai_call").fetchall())
