import json
import os

import psycopg
from pymongo import MongoClient

from documents import reconcile


if __name__ == "__main__":
    with psycopg.connect(os.environ["POSTGRES_DSN"], autocommit=True) as connection:
        with MongoClient(os.environ["MONGO_URI"], uuidRepresentation="standard") as client:
            issues = reconcile(connection, client[os.environ.get("MONGO_DATABASE", "legalcode")])
            print(json.dumps(issues, ensure_ascii=False, indent=2))
            raise SystemExit(1 if issues else 0)
