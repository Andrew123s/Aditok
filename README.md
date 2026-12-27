# Aditok

A free language-learning platform. `backend/` is the API (Python, FastAPI, PostgreSQL). `app/` is the Flutter app for Android, iOS and desktop.

**State:** early development. German A1 works: 12 units of lessons, spoken conversations with the tutor Mara, writing, pronunciation, photos, a word library and a placement test. Other levels and languages are not written yet, and nobody but AI models has checked the German.

## Run it on one computer

You need PostgreSQL 16, [uv](https://docs.astral.sh/uv/) and Flutter 3.50 or newer.

Create the databases once, as a PostgreSQL administrator:

```sql
create role aditok_owner login createrole password 'local';
create database aditok owner aditok_owner;
create database aditok_test owner aditok_owner;
```

Start the backend:

```sh
cd backend
uv run aditok-migrate
uv run aditok-content
uv run uvicorn --factory aditok.main:create_app --port 8000
```

Open `app/` in Android Studio, or start it from a terminal:

```sh
cd app
flutter run
```

The Android emulator reaches the backend by itself. For a real phone, start the backend with `--host 0.0.0.0` and give the app your computer's address: `flutter run --dart-define=ADITOK_API=http://192.168.0.10:8000`.

Mara needs a free key from [Groq](https://console.groq.com/keys). Put `ADITOK_GROQ_KEY=...` in `backend/.env`. A key from [Google AI Studio](https://aistudio.google.com/apikey) as `ADITOK_GOOGLE_KEY` is used when Groq reaches its limit. Google's free tier may learn from what you send, so the backend refuses it outside local use.

For Mara's voice, download the models once (about 230 MB) and name their folder:

```sh
cd backend
uv run aditok-voice ../voice
echo "ADITOK_VOICE_FOLDER=../voice" >> .env
```

## Build the Windows app

`windows/build.ps1` packs the app, its backend, a private PostgreSQL and the voice into one installer. GitHub builds and tries it on every change under "Actions", "Windows app". The installer is not signed yet, so Windows warns about it. A phone on the same Wi-Fi uses the backend of the computer: open Profile, "Use it on my phone".

## Build the Android app

```sh
cd app
ADITOK_SIGNING=/path/to/signing.properties flutter build apk --release --split-per-abi
```

The properties file holds `storeFile`, `password` and `alias`. Keep it out of the repository. Without it the debug key signs the app.

## Check it

```sh
cd backend && uv run ruff check . && uv run mypy && uv run pytest -q
cd app && flutter analyze && flutter test
```

`flutter test tool/screens_test.dart` draws the main screens to `app/build/screens`.

## Settings

Backend settings are environment variables that start with `ADITOK_`, or lines in `backend/.env`, which is never committed. `src/aditok/config.py` lists them. Provider keys belong only there, never in the app.

## Made with

- Mara's voice: [Supertonic 3](https://huggingface.co/Supertone/supertonic-3), OpenRAIL-M.
- Mara's second pair of ears: NVIDIA [FastConformer German](https://huggingface.co/nvidia/stt_de_fastconformer_hybrid_large_pc), CC BY 4.0, converted for [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), Apache 2.0.
- The database in the Windows app: [PostgreSQL](https://www.postgresql.org), PostgreSQL License.
