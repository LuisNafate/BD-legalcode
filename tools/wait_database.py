import os
import time

import psycopg
from pymongo import MongoClient
from pymongo.errors import PyMongoError


for attempt in range(30):
    try:
        with psycopg.connect(os.environ["POSTGRES_DSN"], connect_timeout=2):
            pass
        with MongoClient(os.environ["MONGO_URI"], serverSelectionTimeoutMS=2000) as client:
            client.admin.command("ping")
        break
    except (psycopg.OperationalError, PyMongoError):
        if attempt == 29:
            raise
        time.sleep(1)
