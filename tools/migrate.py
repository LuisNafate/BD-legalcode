"""Apply versioned business DDL atomically and reject changed applied migrations."""
import hashlib
import os
from pathlib import Path

import psycopg

ROOT = Path(__file__).resolve().parents[1]


def migrate(connection):
    with connection.transaction():
        connection.execute("SELECT pg_advisory_xact_lock(73419, 1)")
        connection.execute("""
            CREATE TABLE IF NOT EXISTS schema_migration (
                filename text PRIMARY KEY,
                sha256 char(64) NOT NULL,
                applied_at timestamptz NOT NULL DEFAULT now()
            )
        """)
    for path in sorted((ROOT / "postgres/migrations/draft").glob("*.sql")):
        sql = path.read_text(encoding="utf-8")
        checksum = hashlib.sha256(sql.encode()).hexdigest()
        if not sql.startswith("BEGIN;") or not sql.rstrip().endswith("COMMIT;"):
            raise ValueError(f"Expected transaction boundaries in {path.name}")
        body = sql[len("BEGIN;"):sql.rfind("COMMIT;")]
        with connection.transaction():
            connection.execute("SELECT pg_advisory_xact_lock(73419, 1)")
            old = connection.execute("SELECT sha256 FROM schema_migration WHERE filename=%s", (path.name,)).fetchone()
            if old:
                if old[0] != checksum:
                    raise ValueError(f"Applied migration changed: {path.name}")
                continue
            connection.execute(body)
            connection.execute("INSERT INTO schema_migration(filename,sha256) VALUES(%s,%s)", (path.name, checksum))
            print(f"Applied {path.name}")


if __name__ == "__main__":
    with psycopg.connect(os.environ["POSTGRES_DSN"], autocommit=True) as connection:
        migrate(connection)
