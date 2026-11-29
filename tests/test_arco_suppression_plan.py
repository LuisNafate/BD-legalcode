import os
import runpy
import unittest
from pathlib import Path
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
plan = runpy.run_path(str(ROOT / "postgres/maintenance/plan_arco_suppression.py"))["suppression_plan"]


@unittest.skipUnless(os.getenv("LEGALCODE_ARCO_TEST_DSN"), "Requiere PostgreSQL desechable.")
class SuppressionPlanIntegration(unittest.TestCase):
    def test_deadline_deduplication_and_repeated_plan(self):
        import psycopg

        with psycopg.connect(os.environ["LEGALCODE_ARCO_TEST_DSN"]) as conn:
            if not conn.info.dbname.startswith("legalcode_test_"):
                raise RuntimeError("Solo se admite una base de prueba desechable.")
            try:
                owner, request = uuid4(), uuid4()
                user = conn.execute("""
                    INSERT INTO user_account
                        (public_uuid,email,full_name,password_hash,adult_declared_at,
                         status,deletion_scheduled_at,avatar_storage_key)
                    VALUES (%s,'synthetic@example.test','Sintético','!synthetic',now(),
                            'PENDING_DELETION',now()-interval '1 day','test/avatar')
                    RETURNING id
                """, (owner,)).fetchone()[0]
                conn.execute("""
                    INSERT INTO privacy_request
                        (request_uuid,folio,user_id,request_type,channel,identity_check,
                         status,responded_at,deletion_scheduled_at)
                    VALUES (%s,'ARCO-2026-901',%s,'CANCEL','FORM','SESSION',
                            'BLOCKED',now(),now()+interval '1 day')
                """, (request, user))
                self.assertIsNone(plan(conn, request))
                conn.execute("""
                    UPDATE privacy_request SET deletion_scheduled_at=now()-interval '1 day'
                    WHERE request_uuid=%s
                """, (request,))
                eligible = plan(conn, request)
                self.assertEqual(eligible["knownObjectKeys"], 1)
                self.assertEqual(eligible["registeredSnapshots"], 0)
                self.assertFalse(eligible["postgresLedgerRecorded"])
                self.assertEqual(plan(conn, request), eligible)
                conn.execute("""
                    INSERT INTO privacy_request
                        (request_uuid,folio,user_id,request_type,channel,identity_check,
                         status,responded_at,deletion_scheduled_at)
                    VALUES (%s,'ARCO-2026-902',%s,'CANCEL','FORM','SESSION',
                            'BLOCKED',now(),now()-interval '1 day')
                """, (uuid4(), user))
                self.assertIsNone(plan(conn, request))
            finally:
                conn.rollback()
