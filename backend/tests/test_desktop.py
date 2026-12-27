"""Starts the packaged-server code as its own process, the way the desktop app does."""

import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

import httpx
import psycopg
import pytest

from aditok.desktop import PORT

SERVER = f"http://127.0.0.1:{PORT}/v1"
PROGRAMS = next(iter(sorted(Path("/usr/lib/postgresql").glob("*/bin/initdb"))), None)


@pytest.fixture
def folder(tmp_path_factory):
    if not PROGRAMS or os.name == "nt":
        pytest.skip("needs PostgreSQL's own programs")
    path = tmp_path_factory.mktemp("desktop")
    if os.getuid() == 0:  # PostgreSQL refuses to run as root
        for parent in [path, *path.parents[:2]]:
            parent.chmod(0o755)
        shutil.chown(path, "postgres")
    return path


def start(folder):
    who = {"user": "postgres"} if os.getuid() == 0 else {}
    command = [sys.executable, "-m", "aditok.desktop", str(PROGRAMS.parents[1]), str(folder)]
    server = subprocess.Popen(command, stdin=subprocess.PIPE, **who)
    for _ in range(120):
        assert server.poll() is None, "the server stopped by itself"
        try:
            if httpx.get(f"{SERVER}/health").is_success:
                return server
        except httpx.TransportError:
            time.sleep(0.25)
    raise AssertionError("the server did not answer")


def running(folder):
    return (folder / "database" / "postmaster.pid").exists()


def test_the_server_keeps_a_learner_and_stops_with_the_app(folder):
    server = start(folder)
    guest = httpx.post(f"{SERVER}/guest", json={"display_name": "Ada", "age_confirmed": True})
    me = {"Authorization": f"Bearer {guest.json()['token']}"}
    assert httpx.get(f"{SERVER}/courses").json()
    assert "address" in httpx.get(f"{SERVER}/this-computer").json()
    server.stdin.close()
    assert server.wait(30) == 0
    assert not running(folder)

    # A killed server leaves its database running. The next start takes over from it.
    server = start(folder)
    server.kill()
    server.wait()
    assert running(folder)
    server = start(folder)
    assert httpx.get(f"{SERVER}/me", headers=me).json()["display_name"] == "Ada"
    server.stdin.close()
    server.wait(30)
    assert not running(folder)


def test_the_database_needs_its_password(folder):
    server = start(folder)
    port = (folder / "database" / "postmaster.pid").read_text().split("\n")[3]
    with pytest.raises(psycopg.OperationalError):
        psycopg.connect(f"postgresql://aditok_owner:wrong@127.0.0.1:{port}/postgres")
    server.stdin.close()
    server.wait(30)
