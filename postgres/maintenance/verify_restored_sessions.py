"""Read-only Django session check against the external suppression ledger."""

import argparse
import os
import sys
import zlib
from pathlib import Path
from uuid import UUID

from verify_restored_suppressions import ledger_accounts

SESSION_SALT = "django.contrib.sessions.SessionStore"
ACCOUNT_KEY = "legalcode_account_uuid"


def restored_session_counts(conn, accounts: list[UUID], secret: str) -> tuple[int, int]:
    from django.core.signing import BadSignature, loads

    if not secret:
        raise ValueError("Falta la clave de firma.")
    suppressed = set(accounts)
    restored = unreadable = 0
    with conn.cursor(name="legalcode_restore_sessions") as cursor:
        cursor.execute("SELECT session_data FROM django_session WHERE expire_date > now()")
        for (signed_data,) in cursor:
            try:
                session = loads(signed_data, key=secret, salt=SESSION_SALT, fallback_keys=[])
                if not isinstance(session, dict):
                    raise ValueError("Sesión sin estructura válida.")
                if ACCOUNT_KEY in session and UUID(session[ACCOUNT_KEY]) in suppressed:
                    restored += 1
            except (BadSignature, TypeError, AttributeError, ValueError, zlib.error):
                unreadable += 1
    return restored, unreadable


def main() -> int:
    import psycopg

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ledger", type=Path)
    parser.add_argument("--sha256", required=True)
    args = parser.parse_args()
    try:
        accounts = ledger_accounts(args.ledger.read_bytes(), args.sha256)
        secret = os.environ["DJANGO_SECRET_KEY"]
        with psycopg.connect("", options="-c default_transaction_read_only=on") as conn:
            restored, unreadable = restored_session_counts(conn, accounts, secret)
    except (KeyError, ValueError, OSError, psycopg.Error):
        print("Restauración bloqueada: no se pudo verificar sesiones o ledger.", file=sys.stderr)
        return 2
    if unreadable:
        print(f"Restauración bloqueada: {unreadable} sesiones vigentes no verificables.")
        return 2
    if restored:
        print(f"Restauración bloqueada: {restored} sesiones vigentes de cuentas suprimidas.")
        return 1
    print(f"Sesiones vigentes conformes para {len(accounts)} UUID del ledger externo.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
