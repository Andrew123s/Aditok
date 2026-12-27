# Aditok

A free language-learning platform. `backend/` is the API (Python, FastAPI, PostgreSQL). `app/` is the Flutter app for Android, iOS and desktop.

**State:** early development. Two short German A1 lessons work. The AI tutor and voice are not built yet.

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

## Check it

```sh
cd backend && uv run ruff check . && uv run mypy && uv run pytest -q
cd app && flutter analyze && flutter test
```

`flutter test tool/screens_test.dart` draws the main screens to `app/build/screens`.

## Settings

Backend settings are environment variables that start with `ADITOK_`, or lines in `backend/.env`, which is never committed. `src/aditok/config.py` lists them. Provider keys belong only there, never in the app.
