"""Read-only MongoDB snapshot check against the external suppression ledger."""

import argparse
import os
import sys
from pathlib import Path
from uuid import UUID

from verify_restored_suppressions import ledger_accounts

COLLECTION = "audit_run_snapshots"


def restored_snapshot_count(database, accounts: list[UUID]) -> int:
    if COLLECTION not in database.list_collection_names(filter={"name": COLLECTION}):
        raise ValueError("Falta la colección de snapshots.")
    collection = database[COLLECTION]
    # Batches bound the MongoDB query size even when the external ledger grows.
    return sum(
        collection.count_documents({"owner_user_uuid": {"$in": accounts[start:start + 1000]}})
        for start in range(0, len(accounts), 1000)
    )


def main() -> int:
    from pymongo import MongoClient
    from pymongo.errors import PyMongoError

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ledger", type=Path)
    parser.add_argument("--sha256", required=True, help="Huella obtenida del almacén externo")
    parser.add_argument("--database", required=True, help="Nombre de la restauración aislada")
    args = parser.parse_args()
    try:
        accounts = ledger_accounts(args.ledger.read_bytes(), args.sha256)
        with MongoClient(
            os.environ["MONGO_URI"], uuidRepresentation="standard", serverSelectionTimeoutMS=5000
        ) as client:
            violations = restored_snapshot_count(client[args.database], accounts)
    except (KeyError, ValueError, OSError, PyMongoError):
        print("Restauración bloqueada: no se pudo verificar MongoDB o el ledger.", file=sys.stderr)
        return 2
    if violations:
        print(f"Restauración bloqueada: {violations} snapshots de cuentas suprimidas en MongoDB.")
        return 1
    print(f"MongoDB conforme para {len(accounts)} UUID del ledger externo.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
