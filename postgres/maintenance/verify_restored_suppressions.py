"""Read-only PostgreSQL check against an externally retained suppression ledger."""

import argparse
import hashlib
import hmac
import json
import re
import sys
from pathlib import Path
from uuid import UUID


def ledger_accounts(raw: bytes, expected_sha256: str) -> list[UUID]:
    if not re.fullmatch(r"[0-9a-fA-F]{64}", expected_sha256) or not hmac.compare_digest(
        hashlib.sha256(raw).hexdigest(), expected_sha256.lower()
    ):
        raise ValueError("La huella del ledger externo no coincide.")
    entries = json.loads(raw)
    if not isinstance(entries, list):
        raise ValueError("El ledger externo debe contener una lista de UUID.")
    accounts = [UUID(value) for value in entries if isinstance(value, str)]
    if len(accounts) != len(entries) or len(set(accounts)) != len(accounts):
        raise ValueError("El ledger tiene valores inválidos o repetidos.")
    return accounts


def unsuppressed_count(conn, accounts: list[UUID]) -> int:
    with conn.cursor() as cursor:
        cursor.execute(
            """
            SELECT count(*)
            FROM unnest(%s::uuid[]) AS ledger_entry(user_uuid)
            LEFT JOIN user_account u ON u.public_uuid = ledger_entry.user_uuid
            LEFT JOIN suppression_ledger s ON s.user_public_uuid = ledger_entry.user_uuid
            LEFT JOIN privacy_request p ON p.id = s.request_id AND p.user_id = u.id
            WHERE (u.id IS NOT NULL AND (
                u.status <> 'ANONYMIZED' OR u.email IS NOT NULL
                OR u.full_name <> 'Usuario suprimido'
                OR u.avatar_storage_key IS NOT NULL OR left(u.password_hash, 1) <> '!'
                OR EXISTS (SELECT 1 FROM auth_identity i WHERE i.user_id = u.id)
                OR (p.request_type = 'CANCEL' AND p.status = 'COMPLETED'
                    AND p.postgres_done AND p.mongo_done AND p.files_done) IS NOT TRUE
            )) OR (u.id IS NULL AND s.request_id IS NOT NULL)
            """,
            (accounts,),
        )
        return cursor.fetchone()[0]


def main() -> int:
    import psycopg

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ledger", type=Path)
    parser.add_argument("--sha256", required=True, help="Huella obtenida del almacén externo")
    args = parser.parse_args()
    try:
        accounts = ledger_accounts(args.ledger.read_bytes(), args.sha256)
        # libpq reads PGHOST, PGDATABASE, PGUSER and the configured password file.
        with psycopg.connect("", options="-c default_transaction_read_only=on") as conn:
            violations = unsuppressed_count(conn, accounts)
    except (ValueError, OSError, psycopg.Error):
        print("Restauración bloqueada: no se pudo verificar el ledger o PostgreSQL.", file=sys.stderr)
        return 2
    if violations:
        print(f"Restauración bloqueada: {violations} supresiones pendientes en PostgreSQL.")
        return 1
    print(f"PostgreSQL conforme para {len(accounts)} UUID del ledger externo.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
