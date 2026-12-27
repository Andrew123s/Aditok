"""Applies migrations/*.sql in name order, each once and in its own transaction."""

from pathlib import Path

import psycopg

from aditok.config import get_settings

FOLDER = Path(__file__).parents[2] / "migrations"


def migrate(url: str) -> list[str]:
    applied = []
    with psycopg.connect(url, autocommit=True) as conn:
        conn.execute("select pg_advisory_lock(726401)")
        conn.execute(
            "create table if not exists schema_migration "
            "(name text primary key, applied_at timestamptz not null default now())"
        )
        done = {row[0] for row in conn.execute("select name from schema_migration")}
        for path in sorted(FOLDER.glob("*.sql")):
            if path.name in done:
                continue
            with conn.transaction():
                conn.execute(path.read_bytes())
                conn.execute("insert into schema_migration (name) values (%s)", [path.name])
            applied.append(path.name)
        conn.execute("grant aditok_api to current_user")
    return applied


def main() -> None:
    names = migrate(get_settings().database_url)
    print("Applied: " + ", ".join(names) if names else "Nothing to apply")


if __name__ == "__main__":
    main()
