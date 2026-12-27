"""Runs the whole backend on one computer, database included, for the desktop build.

    aditok-server POSTGRES_FOLDER DATA_FOLDER

The app starts this and holds its input open. When the app closes, or crashes, the input ends and
the server and its database stop. A phone on the same network can use this server too.
"""

import json
import os
import secrets
import shutil
import socket
import subprocess
import sys
import threading
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Annotated, Any

import httpx
import uvicorn
from fastapi import Depends, FastAPI, Request
from pydantic import BaseModel, Field, SecretStr

from aditok.ai_gateway import Gateway
from aditok.config import Settings
from aditok.content import load_all
from aditok.errors import ApiError
from aditok.main import create_app
from aditok.migrate import migrate

PORT = 8317
QUIET = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def own_address() -> str | None:
    """This computer's address on the home network. Nothing is sent."""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        try:
            probe.connect(("192.0.2.1", 9))
        except OSError:
            return None
        return str(probe.getsockname()[0])


def free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return int(probe.getsockname()[1])


def secret(file: Path) -> str:
    if not file.exists():
        file.write_text(secrets.token_urlsafe(32))
        file.chmod(0o600)
    return file.read_text()


class Database:
    """A private PostgreSQL that only this computer can reach."""

    def __init__(self, programs: Path, data: Path) -> None:
        self.programs, self.data = programs / "bin", data / "database"
        self.log, self.password_file = data / "database.log", data / "database.key"
        self.password = secret(self.password_file)

    def _run(self, program: str, *arguments: str, check: bool = True) -> int:
        # The output goes to a file: the database would keep a pipe open and block us for good.
        with self.log.open("a") as log:
            return subprocess.run(  # noqa: S603 - our own programs and paths
                [self.programs / program, *arguments],
                stdin=subprocess.DEVNULL,
                stdout=log,
                stderr=log,
                creationflags=QUIET,
                check=check,
            ).returncode

    def start(self) -> str:
        if not (self.data / "PG_VERSION").exists():
            # Made under another name first, so an interrupted first start is simply repeated.
            new = self.data.with_name("database.new")
            shutil.rmtree(new, ignore_errors=True)
            options = ["-U", "aditok_owner", "-A", "scram-sha-256", "-E", "UTF8", "--no-locale"]
            self._run("initdb", "-D", str(new), "--pwfile", str(self.password_file), *options)
            new.rename(self.data)
        self.stop()  # one left behind by a computer that was switched off or a killed server
        port = free_port()
        listen = f"-p {port} -c listen_addresses=127.0.0.1 -c unix_socket_directories="
        self._run("pg_ctl", "start", "-w", "-t", "60", "-D", str(self.data), "-o", listen)
        return f"postgresql://aditok_owner:{self.password}@127.0.0.1:{port}/postgres"

    def stop(self) -> None:
        self._run("pg_ctl", "stop", "-w", "-m", "fast", "-D", str(self.data), check=False)


class Keys(BaseModel):
    """Null leaves a key as it is and an empty text removes it."""

    groq: Annotated[str, Field(max_length=200)] | None = None
    google: Annotated[str, Field(max_length=200)] | None = None


CHECKS = {
    "groq": "https://api.groq.com/openai/v1/models",
    "google": "https://generativelanguage.googleapis.com/v1beta/openai/models",
}


def add_keys(app: FastAPI, data: Path) -> None:
    """Lets the person at this computer, and nobody else, set the keys of the AI services."""
    file = data / "ai-keys.json"

    def read() -> dict[str, str]:
        return dict(json.loads(file.read_text())) if file.exists() else {}

    def here(request: Request) -> None:
        if not request.client or request.client.host != "127.0.0.1":
            raise ApiError(403, "only_here", "Keys can be changed on the computer itself only.")

    def use(keys: dict[str, str]) -> None:
        found = Settings(
            groq_key=SecretStr(keys["groq"]) if keys.get("groq") else None,
            google_key=SecretStr(keys["google"]) if keys.get("google") else None,
        )
        gateway: Gateway = app.state.gateway
        gateway.replace(found.ai_providers, found.ai_listeners)

    outer = app.router.lifespan_context

    @asynccontextmanager
    async def lifespan(started: FastAPI) -> AsyncIterator[Any]:
        async with outer(started) as state:
            if file.exists():
                use(read())
            yield state

    app.router.lifespan_context = lifespan

    @app.get("/v1/keys", dependencies=[Depends(here)])
    def which() -> dict[str, bool]:
        keys = read()
        return {name: bool(keys.get(name)) for name in CHECKS}

    @app.put("/v1/keys", dependencies=[Depends(here)])
    def change(body: Keys) -> dict[str, bool]:
        keys = read()
        for name, key in body.model_dump(exclude_none=True).items():
            key = key.strip()
            if key:
                try:
                    answer = httpx.get(
                        CHECKS[name], headers={"Authorization": f"Bearer {key}"}, timeout=15
                    )
                except httpx.HTTPError as error:
                    raise ApiError(502, "no_internet", "The service did not answer.") from error
                if not answer.is_success:
                    raise ApiError(422, "key_refused", f"{name.capitalize()} refused this key.")
            keys[name] = key
        file.touch(mode=0o600)
        file.write_text(json.dumps(keys))
        use(keys)
        return {name: bool(keys.get(name)) for name in CHECKS}


def run(programs: Path, data: Path) -> None:
    data.mkdir(parents=True, exist_ok=True)
    os.chdir(data)  # settings such as provider keys are read from a .env file here
    # Taken first, so a second copy stops here and never touches the first one's database.
    listener = socket.socket()
    if os.name != "nt":
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(("0.0.0.0", PORT))  # noqa: S104 - phones on the home network may connect
    database = Database(programs, data)
    try:
        url = database.start()
        migrate(url)
        load_all(url)
        token_secret = SecretStr(secret(data / "sign-in.key"))
        settings = Settings(
            database_url=url,
            local_token_secret=token_secret,
            voice_folder=programs.parent / "voice",
        )
        app = create_app(settings)
        add_keys(app, data)

        @app.get("/v1/this-computer")
        def this_computer() -> dict[str, str | None]:
            address = own_address()
            return {"address": f"{address}:{PORT}" if address else None}

        server = uvicorn.Server(uvicorn.Config(app, log_config=None, timeout_keep_alive=75))

        def stop_with_the_app() -> None:
            while os.read(0, 1024):  # sys.stdin is missing in a program without a window
                pass
            server.should_exit = True

        threading.Thread(target=stop_with_the_app, daemon=True).start()
        server.run(sockets=[listener])
    finally:
        database.stop()


def main() -> None:
    data = Path(sys.argv[2]).resolve()
    data.mkdir(parents=True, exist_ok=True)
    try:
        run(Path(sys.argv[1]).resolve(), data)
    except Exception as error:
        # Kept beside the data, because this program has no window.
        (data / "server-problem.txt").write_text(f"{type(error).__name__}: {error}\n")
        raise


if __name__ == "__main__":
    main()
