"""Inspect one due ARCO cancellation without modifying the source systems."""

import argparse
import json
import sys
from uuid import UUID


def suppression_plan(conn, request_uuid: UUID) -> dict | None:
    with conn.cursor() as cursor:
        cursor.execute(
            """
            SELECT p.postgres_done, p.mongo_done, p.files_done,
                   EXISTS (SELECT 1 FROM suppression_ledger s WHERE s.request_id = p.id),
                   (SELECT count(*) FROM audit_run a
                    WHERE a.initiated_by = u.id AND a.snapshot_revision_uuid IS NOT NULL),
                   (SELECT count(*) FROM (
                       SELECT d.storage_key FROM generated_document d WHERE d.owner_user_id = u.id
                       UNION SELECT u.avatar_storage_key WHERE u.avatar_storage_key IS NOT NULL
                   ) AS known_objects)
            FROM privacy_request p
            JOIN user_account u ON u.id = p.user_id
            WHERE p.request_uuid = %s
              AND p.request_type = 'CANCEL'
              AND p.status IN ('BLOCKED', 'EXECUTING')
              AND p.responded_at IS NOT NULL
              AND p.deletion_scheduled_at <= statement_timestamp()
              AND (
                  (u.status = 'PENDING_DELETION'
                   AND u.deletion_scheduled_at <= statement_timestamp() AND NOT p.postgres_done)
                  OR (u.status = 'ANONYMIZED' AND p.status = 'EXECUTING' AND p.postgres_done)
              )
              AND NOT EXISTS (
                  SELECT 1 FROM privacy_request other
                  WHERE other.user_id = u.id AND other.request_type = 'CANCEL'
                    AND other.status IN ('BLOCKED', 'EXECUTING') AND other.id <> p.id
              )
            """,
            (request_uuid,),
        )
        row = cursor.fetchone()
    if row is None:
        return None
    pg, mongo, files, ledger, snapshots, objects = row
    return {
        "postgresConfirmed": pg,
        "mongoConfirmed": mongo,
        "objectsConfirmed": files,
        "postgresLedgerRecorded": ledger,
        "registeredSnapshots": snapshots,
        "knownObjectKeys": objects,
    }


def main() -> int:
    import psycopg

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("request_uuid", type=UUID)
    args = parser.parse_args()
    try:
        with psycopg.connect("", options="-c default_transaction_read_only=on") as conn:
            plan = suppression_plan(conn, args.request_uuid)
    except psycopg.Error:
        print("No se pudo comprobar la preparación de la supresión.", file=sys.stderr)
        return 2
    if plan is None:
        print("Solicitud no elegible: revisa estado, plazo y cancelaciones concurrentes.")
        return 1
    print(json.dumps(plan))
    return 0


if __name__ == "__main__":
    sys.exit(main())
