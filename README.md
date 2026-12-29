# Aditok

A free language-learning app: 16 languages, each from the first words to C2. `app/` is the Flutter app for Android, iOS and desktop. It needs no server: `app/lib/engine/` holds the lessons, the learner's record and the tutor. `backend/` holds what builds and checks the courses, and an API (Python, FastAPI, PostgreSQL) for a later version with accounts. The API teaches German A1 only and gives the same answers there as the app.

**State:** early development. English, German, French, Spanish, Czech, Italian, Portuguese, Dutch, Mandarin Chinese, Japanese, Korean, Arabic, Russian, Turkish, Hindi and Swahili can be learned from English, and English from each of the others. Every course has lessons, texts, dialogues, a placement test and conversations with the tutor Mara. Nobody but programs and AI models has checked the content.

## Run it on one computer

You need Flutter 3.50 or newer. Open `app/` in Android Studio, or start it from a terminal:

```sh
cd app
flutter run
```

Mara needs a free key from [Groq](https://console.groq.com/keys), which each learner pastes in the app. A key from [Google AI Studio](https://aistudio.google.com/apikey) is used when Groq reaches its limit. Google's free tier may learn from what you send.

For Mara's voice, [uv](https://docs.astral.sh/uv/) downloads the models once (about 300 MB unpacked). On a computer they belong in a folder `voice` beside the built program:

```sh
cd backend
uv run aditok-voice ../app/build/linux/x64/debug/bundle/voice
```

### The API

It needs PostgreSQL 16. Create the databases once, as a PostgreSQL administrator:

```sql
create role aditok_owner login createrole password 'local';
create database aditok owner aditok_owner;
create database aditok_test owner aditok_owner;
```

```sh
cd backend
uv run aditok-migrate
uv run aditok-content
uv run uvicorn --factory aditok.main:create_app --port 8000
```

`flutter run --dart-define=ADITOK_API=http://localhost:8000` uses it. Its keys go in `backend/.env` as `ADITOK_GROQ_KEY` and `ADITOK_GOOGLE_KEY`, and its voice folder as `ADITOK_VOICE_FOLDER`.

## Build the Windows app

`windows/build.ps1` packs the app and the voice into one installer. GitHub builds and tries it on every change under "Actions", "Windows app". The installer is not signed yet, so Windows warns about it.

## Build the Android app

The app holds no speech models. On the phone a learner downloads the voice for their language once (`app/lib/engine/packs.dart`), from the same releases that `aditok-voice` installs on a computer. Until then the phone's own voice reads aloud. Change both lists together.

```sh
cd app
ADITOK_SIGNING=/path/to/signing.properties flutter build apk --release --split-per-abi
```

The properties file holds `storeFile`, `password` and `alias`. Keep it out of the repository. Without it the debug key signs the app. The learner pastes their own AI key in the app, which keeps it in the phone's secure storage. Never build a key into the app.

## Check it

```sh
cd backend && uv run ruff check . && uv run mypy && uv run pytest -q
cd app && flutter analyze && TZ=UTC flutter test
```

The backend and the engine in the app must give the same answers. After a change to the course or to what the backend answers, write both files again and run the app's tests:

```sh
cd backend
uv run aditok-content ../app/test/de-a1.json
uv run --with time-machine python tests/record.py
```

`tests/record.py` needs one more database, `aditok_record_test`, owned by `aditok_owner`.

`flutter test tool/screens_test.dart` draws the main screens to `app/build/screens`.

## Settings

Backend settings are environment variables that start with `ADITOK_`, or lines in `backend/.env`, which is never committed. `src/aditok/config.py` lists them. The server's provider keys belong only there.

## Made with

- Mara's voice: [Supertonic 3](https://huggingface.co/Supertone/supertonic-3), OpenRAIL-M.
- Mara's second pair of ears: NVIDIA [FastConformer German](https://huggingface.co/nvidia/stt_de_fastconformer_hybrid_large_pc), CC BY 4.0, converted for [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), Apache 2.0.
- The Chinese voice: [Piper](https://github.com/OHF-Voice/piper1-gpl) "chaowen". Its recordings are CC0, but it was trained further from a voice whose recordings are not for commercial use.
- The Swahili voice: Piper "lanfrica", from the [Kiswahili TTS dataset](https://lanfrica.com/record/kiswahili-tts-dataset).
