from collections.abc import Iterator
from contextlib import contextmanager
from typing import Any
from uuid import UUID

from psycopg import Connection
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

Row = dict[str, Any]
Conn = Connection[Row]


def open_pool(url: str) -> ConnectionPool[Conn]:
    return ConnectionPool(url, kwargs={"row_factory": dict_row}, min_size=1, max_size=10, open=True)


@contextmanager
def session(pool: ConnectionPool[Conn], profile_id: UUID | None = None) -> Iterator[Conn]:
    """One transaction as the restricted role, seeing only this learner's rows."""
    with pool.connection() as conn:
        conn.execute("set local role aditok_api")
        conn.execute(
            "select set_config('app.profile_id', %s, true)", [str(profile_id) if profile_id else ""]
        )
        yield conn
