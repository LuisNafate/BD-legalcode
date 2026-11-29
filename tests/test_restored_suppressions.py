import hashlib
import runpy
import unittest
from pathlib import Path
from unittest.mock import MagicMock
from uuid import UUID


CHECK = runpy.run_path(str(
    Path(__file__).resolve().parents[1] / "postgres/maintenance/verify_restored_suppressions.py"
))
ACCOUNT = UUID("10000000-0000-4000-8000-000000000001")


class RestoredSuppressionsTests(unittest.TestCase):
    def test_reads_only_the_snapshot_matching_the_external_digest(self):
        raw = f'["{ACCOUNT}"]'.encode()
        digest = hashlib.sha256(raw).hexdigest()
        self.assertEqual(CHECK["ledger_accounts"](raw, digest), [ACCOUNT])
        with self.assertRaises(ValueError):
            CHECK["ledger_accounts"](b"[]", digest)

    def test_rejects_invalid_or_duplicate_accounts(self):
        for raw in (b"{}", b"[null]", b'["broken"]', f'["{ACCOUNT}","{ACCOUNT}"]'.encode()):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                CHECK["ledger_accounts"](raw, hashlib.sha256(raw).hexdigest())

    def test_restored_violation_count_is_returned_without_account_details(self):
        conn = MagicMock()
        cursor = conn.cursor.return_value.__enter__.return_value
        cursor.fetchone.return_value = (1,)
        self.assertEqual(CHECK["unsuppressed_count"](conn, [ACCOUNT]), 1)
        sql, args = cursor.execute.call_args.args
        self.assertIn("FROM unnest(%s::uuid[])", sql)
        self.assertEqual(args, ([ACCOUNT],))
