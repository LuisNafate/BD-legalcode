import sys
import unittest
from pathlib import Path
from unittest.mock import MagicMock
from uuid import UUID

from django.core.signing import TimestampSigner

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "postgres/maintenance"))
from verify_restored_sessions import ACCOUNT_KEY, SESSION_SALT, restored_session_counts
sys.path.pop(0)

SECRET = "synthetic-session-signing-key"
ACCOUNT = UUID("10000000-0000-4000-8000-000000000001")
OTHER = UUID("10000000-0000-4000-8000-000000000002")


class RestoredSessionsTests(unittest.TestCase):
    def setUp(self):
        self.conn = MagicMock()
        self.cursor = self.conn.cursor.return_value.__enter__.return_value
        self.signer = TimestampSigner(key=SECRET, salt=SESSION_SALT, fallback_keys=[])

    def test_counts_only_sessions_for_suppressed_accounts(self):
        self.cursor.__iter__.return_value = iter([
            (self.signer.sign_object({ACCOUNT_KEY: str(ACCOUNT)}, compress=True),),
            (self.signer.sign_object({ACCOUNT_KEY: str(OTHER)}),),
            (self.signer.sign_object({"anonymous": True}),),
        ])
        self.assertEqual(restored_session_counts(self.conn, [ACCOUNT], SECRET), (1, 0))
        self.cursor.execute.assert_called_once_with(
            "SELECT session_data FROM django_session WHERE expire_date > now()"
        )

    def test_bad_signatures_and_invalid_payloads_are_unverifiable(self):
        self.cursor.__iter__.return_value = iter([
            (self.signer.sign_object({ACCOUNT_KEY: str(ACCOUNT)}) + "tampered",),
            (self.signer.sign_object({ACCOUNT_KEY: []}),),
            (self.signer.sign_object([str(ACCOUNT)]),),
        ])
        self.assertEqual(restored_session_counts(self.conn, [], SECRET), (0, 3))

    def test_an_empty_secret_blocks_verification(self):
        with self.assertRaises(ValueError):
            restored_session_counts(self.conn, [], "")
        self.conn.cursor.assert_not_called()
