import hashlib
import json
import runpy
import unittest
from pathlib import Path
from unittest.mock import MagicMock

from botocore.exceptions import ClientError

CHECK = runpy.run_path(str(
    Path(__file__).resolve().parents[1] / "postgres/maintenance/verify_restored_objects.py"
))


class RestoredObjectsTests(unittest.TestCase):
    def test_manifest_requires_the_exact_digest_and_destination(self):
        raw = json.dumps({"bucket": "isolated", "object_keys": ["examples/synthetic.pdf"]}).encode()
        digest = hashlib.sha256(raw).hexdigest()
        parse = CHECK["suppressed_object_keys"]
        self.assertEqual(parse(raw, digest, "isolated"), ["examples/synthetic.pdf"])
        with self.assertRaises(ValueError):
            parse(raw, digest, "wrong-bucket")
        with self.assertRaises(ValueError):
            parse(b"{}", digest, "isolated")

    def test_missing_object_is_clear_but_recovered_object_blocks(self):
        storage = MagicMock()
        storage.head_object.side_effect = [
            ClientError({"ResponseMetadata": {"HTTPStatusCode": 404}, "Error": {"Code": "404"}},
                        "HeadObject"),
            {},
        ]
        self.assertEqual(CHECK["restored_object_count"](storage, "isolated", ["missing", "found"]), 1)
        storage.head_bucket.assert_called_once_with(Bucket="isolated")

    def test_permission_failure_is_not_accepted_as_absence(self):
        storage = MagicMock()
        storage.head_object.side_effect = ClientError(
            {"ResponseMetadata": {"HTTPStatusCode": 403}, "Error": {"Code": "AccessDenied"}},
            "HeadObject",
        )
        with self.assertRaises(ClientError):
            CHECK["restored_object_count"](storage, "isolated", ["private"])

    def test_empty_manifest_still_requires_access_to_the_expected_bucket(self):
        storage = MagicMock()
        storage.head_bucket.side_effect = ClientError(
            {"ResponseMetadata": {"HTTPStatusCode": 404}, "Error": {"Code": "404"}},
            "HeadBucket",
        )
        with self.assertRaises(ClientError):
            CHECK["restored_object_count"](storage, "isolated", [])
        storage.head_object.assert_not_called()
