# Aditok

A free language-learning platform. `backend/` is the API (Python, FastAPI, PostgreSQL). `app/` is the Flutter app for Android, iOS and desktop. On a phone the app needs no server: `app/lib/engine/` holds the lessons, the learner's record and the tutor, and gives the same answers as the API.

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

On a computer the app uses that backend. On a phone or an emulator it uses its own engine, unless you name a server: `flutter run --dart-define=ADITOK_API=http://10.0.2.2:8000` for the emulator.

Mara needs a free key from [Groq](https://console.groq.com/keys). Put `ADITOK_GROQ_KEY=...` in `backend/.env`. A key from [Google AI Studio](https://aistudio.google.com/apikey) as `ADITOK_GOOGLE_KEY` is used when Groq reaches its limit. Google's free tier may learn from what you send, so the backend refuses it outside local use.

For Mara's voice, download the models once (about 230 MB) and name their folder:

```sh
cd backend
uv run aditok-voice ../voice
echo "ADITOK_VOICE_FOLDER=../voice" >> .env
```

## Build the Windows app

`windows/build.ps1` packs the app, its backend, a private PostgreSQL and the voice into one installer. GitHub builds and tries it on every change under "Actions", "Windows app". The installer is not signed yet, so Windows warns about it.

## Build the Android app

Put Mara's voice into the app once (about 270 MB, not in the repository). Without it the app works, but silently:

```sh
cd backend
uv run aditok-voice ../app/android/app/src/main/assets/voice
```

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
uv run aditok-content ../app/assets/course/de-a1.json
uv run --with time-machine python tests/record.py
```

`tests/record.py` needs one more database, `aditok_record_test`, owned by `aditok_owner`.

`flutter test tool/screens_test.dart` draws the main screens to `app/build/screens`.

## Settings

Backend settings are environment variables that start with `ADITOK_`, or lines in `backend/.env`, which is never committed. `src/aditok/config.py` lists them. The server's provider keys belong only there.

## Made with

- Mara's voice: [Supertonic 3](https://huggingface.co/Supertone/supertonic-3), OpenRAIL-M.
- Mara's second pair of ears: NVIDIA [FastConformer German](https://huggingface.co/nvidia/stt_de_fastconformer_hybrid_large_pc), CC BY 4.0, converted for [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), Apache 2.0.
- The database in the Windows app: [PostgreSQL](https://www.postgresql.org), PostgreSQL License.
