"""Integration tests against disposable PostgreSQL 17 and MongoDB 8 databases."""
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import uuid
from datetime import datetime, timezone, timedelta

import psycopg
from bson import ObjectId
from pymongo import MongoClient
from pymongo.errors import WriteError, DuplicateKeyError

ROOT = Path(__file__).resolve().parents[1]


def module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


installer = module("install_mongo", ROOT / "mongodb/schemas/install.py")
documents = module("documents", ROOT / "tools/documents.py")
migrator = module("migrate", ROOT / "tools/migrate.py")
restore_check = module(
    "restore_check", ROOT / "postgres/maintenance/verify_restored_suppressions.py"
)


class DatabaseIntegration(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pg = psycopg.connect(os.environ["POSTGRES_DSN"], autocommit=True)
        if cls.pg.info.server_version // 10000 != 17:
            raise RuntimeError("Integration target must be PostgreSQL 17")
        cls.client = MongoClient(os.environ["MONGO_URI"], uuidRepresentation="standard")
        if cls.client.server_info()["versionArray"][0] != 8:
            raise RuntimeError("Integration target must be MongoDB 8")
        cls.mongo_name = os.environ["MONGO_TEST_DB"]
        if not cls.mongo_name.startswith("legalcode_test_"):
            raise RuntimeError("Expected an explicitly disposable MongoDB database")
        cls.mongo = cls.client[cls.mongo_name]
        migrator.migrate(cls.pg)
        migrator.migrate(cls.pg)  # Already-applied files must be checked and skipped.
        cls.pg.execute((ROOT / "postgres/seeds/001_catalogs.sql").read_text(encoding="utf-8"))
        cls.pg.execute((ROOT / "postgres/security.sql").read_text(encoding="utf-8"))
        installer.install(cls.mongo)
        installer.install(cls.mongo)

    @classmethod
    def tearDownClass(cls):
        cls.pg.close()
        cls.client.drop_database(cls.mongo_name)
        cls.client.close()

    def setUp(self):
        self.transaction = self.pg.transaction()
        self.transaction.__enter__()
        self.addCleanup(self.transaction.__exit__, RuntimeError, RuntimeError("test rollback"), None)

    def rejected(self, sql, parameters=()):
        with self.assertRaises(psycopg.IntegrityError):
            with self.pg.transaction():
                self.pg.execute(sql, parameters)
                self.pg.execute("SET CONSTRAINTS ALL IMMEDIATE")

    def account(self):
        return self.pg.execute("""
            INSERT INTO user_account(public_uuid,email,full_name,password_hash,adult_declared_at,status)
            VALUES(%s,%s,'Synthetic Test','!synthetic',now(),'ACTIVE') RETURNING id
        """, (uuid.uuid4(), f"{uuid.uuid4()}@example.test")).fetchone()[0]

    def fixture(self, published=True):
        course_uuid = uuid.uuid4()
        # Use a distinct code per test by reusing the catalog and rolling back.
        course_id = self.pg.execute("""
            INSERT INTO course(public_uuid,code,title,description)
            VALUES(%s,'LFDA','Synthetic course','Only test data') RETURNING id
        """, (course_uuid,)).fetchone()[0]
        version_id = self.pg.execute("""
            INSERT INTO course_version(public_uuid,course_id,version_no) VALUES(%s,%s,1) RETURNING id
        """, (uuid.uuid4(), course_id)).fetchone()[0]
        level_id = self.pg.execute("""
            INSERT INTO level(public_uuid,course_version_id,position,title) VALUES(%s,%s,1,'Synthetic level') RETURNING id
        """, (uuid.uuid4(), version_id)).fetchone()[0]
        source_uuid = uuid.uuid4()
        source_id = self.pg.execute("""
            INSERT INTO legal_source(public_uuid,revision,legal_code,article,didactic_summary,official_url,
                retrieved_at,checksum,effective_from,status)
            VALUES(%s,1,'LFDA','TEST','Synthetic citation','https://example.test',current_date,%s,current_date,'PUBLISHED')
            RETURNING id
        """, (source_uuid, "a"*64)).fetchone()[0]
        revisions = []
        for index in range(40):
            revision_uuid = uuid.uuid4()
            document = {
                "_id": ObjectId(), "exercise_uuid": uuid.uuid4(), "revision_uuid": revision_uuid,
                "revision": 1, "schema_version": 1, "created_at": datetime.now(timezone.utc),
                "published_at": datetime.now(timezone.utc),
                "course_uuid": course_uuid, "type": "TRUE_FALSE", "prompt": "Synthetic question",
                "interaction": {}, "answer_spec": {"value": True},
                "feedback": {"correct": "Correct", "incorrect": "Synthetic explanation"},
                "legal_basis": [{"source_uuid": source_uuid, "revision": 1, "is_primary": True}],
                "difficulty": "BASIC", "status": "PUBLISHED",
            }
            document["checksum"] = documents.checksum(document)
            documents.validate_semantics(document, "exercise_versions")
            self.mongo.exercise_versions.insert_one(document)
            self.pg.execute("""
                INSERT INTO document_revision_registry(revision_uuid,entity_uuid,entity_type,mongo_collection,
                    mongo_document_id,revision_no,schema_version,checksum)
                VALUES(%s,%s,'EXERCISE','exercise_versions',%s,1,1,%s)
            """, (revision_uuid, document["exercise_uuid"], str(document["_id"]), document["checksum"]))
            self.pg.execute("INSERT INTO revision_legal_basis VALUES(%s,%s,true)", (revision_uuid, source_id))
            self.pg.execute("UPDATE document_revision_registry SET status='PUBLISHED' WHERE revision_uuid=%s", (revision_uuid,))
            if index < 10:
                self.pg.execute("INSERT INTO level_item_ref VALUES(%s,%s,%s)", (level_id, index+1, revision_uuid))
            self.pg.execute("INSERT INTO mastery_pool_item VALUES(%s,%s,%s)", (version_id, revision_uuid, index < 10))
            revisions.append(revision_uuid)
        publication_uuid = uuid.uuid4()
        self.pg.execute("""
            INSERT INTO document_revision_registry(revision_uuid,entity_uuid,entity_type,mongo_collection,
                mongo_document_id,revision_no,schema_version,checksum,status)
            VALUES(%s,%s,'COURSE_PUBLICATION','course_publications',%s,1,1,%s,'PUBLISHED')
        """, (publication_uuid, course_uuid, str(ObjectId()), "b"*64))
        self.pg.execute("UPDATE level SET status='PUBLISHED' WHERE id=%s", (level_id,))
        self.pg.execute("UPDATE course_version SET publication_uuid=%s,checksum=%s WHERE id=%s",
                        (publication_uuid, "b"*64, version_id))
        if published:
            self.pg.execute("UPDATE course_version SET status='PUBLISHED' WHERE id=%s", (version_id,))
            self.pg.execute("SET CONSTRAINTS ALL IMMEDIATE")
        return course_id, version_id, level_id, revisions, source_id

    def attempt(self, user, version, level):
        return self.pg.execute("SELECT start_learning_attempt(%s,%s,%s,%s)",
                               (user, version, level, uuid.uuid4())).fetchone()[0]

    def answer_all(self, user, attempt_id, mistakes=0):
        items = self.pg.execute("SELECT id FROM attempt_item WHERE attempt_id=%s ORDER BY sequence_no", (attempt_id,)).fetchall()
        for index, (item_id,) in enumerate(items):
            self.pg.execute("SELECT record_attempt_answer(%s,%s,%s,%s,%s)",
                            (user, item_id, uuid.uuid4(), '{"value":true}', index >= mistakes))
            if index == 2 and mistakes >= 3:
                break

    def test_inventory(self):
        count = self.pg.execute("""
            SELECT count(*) FROM information_schema.tables WHERE table_schema='public' AND table_type='BASE TABLE'
        """).fetchone()[0]
        self.assertEqual(count, 45)  # 43 report tables + idempotency + technical migration ledger.
        self.assertEqual(set(self.mongo.list_collection_names()), set(installer.SCHEMAS))

    def test_worker_concurrency(self):
        # A second connection sees a committed event but skips a locked claim.
        event_uuid=uuid.uuid4()
        with psycopg.connect(os.environ["POSTGRES_DSN"],autocommit=True) as setup:
            setup.execute("""
                INSERT INTO outbox_event(event_uuid,event_type,aggregate_uuid)
                VALUES(%s,'test.concurrent',%s)
            """,(event_uuid,uuid.uuid4()))
        try:
            with psycopg.connect(os.environ["POSTGRES_DSN"]) as first, psycopg.connect(os.environ["POSTGRES_DSN"]) as other:
                claimed=first.execute("SELECT event_uuid FROM claim_outbox_event('test.concurrent')").fetchone()
                self.assertEqual(claimed[0],event_uuid)
                self.assertIsNone(other.execute("SELECT event_uuid FROM claim_outbox_event('test.concurrent')").fetchone())
                first.rollback()
                self.assertEqual(other.execute("SELECT event_uuid FROM claim_outbox_event('test.concurrent')").fetchone()[0],event_uuid)
                other.rollback()
        finally:
            with psycopg.connect(os.environ["POSTGRES_DSN"],autocommit=True) as cleanup:
                cleanup.execute("DELETE FROM outbox_event WHERE event_uuid=%s",(event_uuid,))

    def test_runtime_permissions(self):
        self.pg.execute("SET LOCAL ROLE legalcode_app")
        self.pg.execute("SELECT * FROM learning_metrics")
        for sql in ("DELETE FROM user_account","SELECT * FROM schema_migration",
                    "CREATE TABLE forbidden_table(id integer)"):
            with self.assertRaises(psycopg.errors.InsufficientPrivilege):
                with self.pg.transaction():
                    self.pg.execute(sql)

    def test_publication_and_rn02(self):
        _, version, level, revisions, _ = self.fixture(published=False)
        self.pg.execute("DELETE FROM level_item_ref WHERE level_id=%s AND position=10", (level,))
        self.rejected("UPDATE course_version SET status='PUBLISHED' WHERE id=%s", (version,))
        self.pg.execute("INSERT INTO level_item_ref VALUES(%s,10,%s)", (level, revisions[9]))
        self.pg.execute("DELETE FROM mastery_pool_item WHERE course_version_id=%s AND revision_uuid=%s", (version, revisions[-1]))
        self.rejected("UPDATE course_version SET status='PUBLISHED' WHERE id=%s", (version,))
        self.pg.execute("INSERT INTO mastery_pool_item VALUES(%s,%s,false)", (version, revisions[-1]))
        self.pg.execute("UPDATE course_version SET status='PUBLISHED' WHERE id=%s", (version,))
        self.pg.execute("SET CONSTRAINTS ALL IMMEDIATE")
        self.rejected("DELETE FROM level_item_ref WHERE level_id=%s", (level,))
        self.rejected("UPDATE document_revision_registry SET checksum=%s WHERE revision_uuid=%s", ("c"*64,revisions[0]))
        self.rejected("""
            INSERT INTO document_revision_registry(revision_uuid,entity_uuid,entity_type,mongo_collection,
              mongo_document_id,revision_no,schema_version,checksum,status)
            VALUES(%s,%s,'EXERCISE','exercise_versions',%s,1,1,%s,'PUBLISHED')
        """, (uuid.uuid4(),uuid.uuid4(),str(ObjectId()),"d"*64))

    def test_learning_idempotency_progress_and_certificate(self):
        _, version, level, _, _ = self.fixture()
        user = self.account()
        self.rejected("SELECT start_learning_attempt(%s,%s,NULL,%s)", (user,version,uuid.uuid4()))
        attempt = self.attempt(user,version,level)
        item = self.pg.execute("SELECT id FROM attempt_item WHERE attempt_id=%s ORDER BY sequence_no LIMIT 1", (attempt,)).fetchone()[0]
        key = uuid.uuid4()
        answer = self.pg.execute("SELECT record_attempt_answer(%s,%s,%s,%s,false)", (user,item,key,'{"value":false}')).fetchone()[0]
        self.assertEqual(self.pg.execute("SELECT record_attempt_answer(%s,%s,%s,%s,false)", (user,item,key,'{"value":false}')).fetchone()[0],answer)
        self.rejected("SELECT record_attempt_answer(%s,%s,%s,%s,true)", (user,item,key,'{"value":true}'))
        self.assertEqual(self.pg.execute("SELECT lives_remaining FROM learning_attempt WHERE id=%s",(attempt,)).fetchone()[0],2)
        items = self.pg.execute("SELECT id FROM attempt_item WHERE attempt_id=%s AND sequence_no>1 ORDER BY sequence_no",(attempt,)).fetchall()
        for (item_id,) in items:
            self.pg.execute("SELECT record_attempt_answer(%s,%s,%s,%s,true)",(user,item_id,uuid.uuid4(),'{}'))
        retry = self.attempt(user,version,level)
        self.answer_all(user,retry,2)
        self.assertEqual(self.pg.execute("SELECT best_stars,best_score FROM level_progress WHERE user_id=%s",(user,)).fetchone(),(4,90))
        mastery = self.attempt(user,version,None)
        self.answer_all(user,mastery)
        self.assertEqual(self.pg.execute("SELECT course_score FROM course_progress WHERE user_id=%s",(user,)).fetchone()[0],96)
        certificate_id=uuid.uuid4()
        self.pg.execute("""
            INSERT INTO certificate(id,folio,user_id,course_version_id,mastery_attempt_id,holder_name,course_title,version_no,score)
            VALUES(%s,'LC-2026-000001',%s,%s,%s,'Test','Synthetic course',1,96)
        """,(certificate_id,user,version,mastery))
        self.rejected("UPDATE certificate SET holder_name='Other' WHERE id=%s",(certificate_id,))
        self.rejected("""
            INSERT INTO certificate(id,folio,user_id,course_version_id,mastery_attempt_id,holder_name,course_title,version_no,score)
            VALUES(%s,'LC-2026-000002',%s,%s,%s,'Test','Synthetic course',1,96)
        """,(uuid.uuid4(),user,version,mastery))
        self.pg.execute("UPDATE certificate SET status='REPLACED' WHERE id=%s",(certificate_id,))
        self.pg.execute("""
            INSERT INTO certificate(id,folio,user_id,course_version_id,mastery_attempt_id,holder_name,
                course_title,version_no,score,replaces_certificate_id)
            VALUES(%s,'LC-2026-000002',%s,%s,%s,'Rectified Test','Synthetic course',1,96,%s)
        """,(uuid.uuid4(),user,version,mastery,certificate_id))
        self.assertEqual(self.pg.execute("SELECT count(*) FROM certificate WHERE user_id=%s AND status='VALID'",(user,)).fetchone()[0],1)

    def test_three_errors_close_attempt(self):
        _,version,level,_,_=self.fixture()
        user=self.account()
        attempt=self.attempt(user,version,level)
        self.answer_all(user,attempt,3)
        self.assertEqual(self.pg.execute("SELECT status,lives_remaining FROM learning_attempt WHERE id=%s",(attempt,)).fetchone(),('FAILED',0))
        self.assertEqual(self.pg.execute("SELECT count(*) FROM level_progress WHERE user_id=%s",(user,)).fetchone()[0],0)

    def test_privacy_calendar_and_close(self):
        user=self.account()
        account_uuid = self.pg.execute(
            "SELECT public_uuid FROM user_account WHERE id=%s", (user,)
        ).fetchone()[0]
        self.assertEqual(restore_check.unsuppressed_count(self.pg, [account_uuid]), 1)
        self.pg.execute("INSERT INTO non_working_day VALUES('2026-12-07','Synthetic holiday')")
        self.assertEqual(str(self.pg.execute("SELECT add_working_days('2026-12-04',1)").fetchone()[0]),"2026-12-08")
        request=self.pg.execute("""
            INSERT INTO privacy_request(request_uuid,folio,user_id,request_type,channel,identity_check,received_at)
            VALUES(%s,'ARCO-2026-0001',%s,'CANCEL','FORM','SESSION',now()-interval '60 days') RETURNING id
        """,(uuid.uuid4(),user)).fetchone()[0]
        self.pg.execute("UPDATE privacy_request SET deletion_scheduled_at=now()-interval '1 day' WHERE id=%s",(request,))
        self.rejected("""
            UPDATE privacy_request SET status='COMPLETED',executed_at=now(),resolution='Test',
                postgres_done=true,mongo_done=true,files_done=true WHERE id=%s
        """,(request,))
        self.pg.execute("UPDATE user_account SET email=NULL,status='ANONYMIZED',full_name='Usuario suprimido' WHERE id=%s",(user,))
        self.pg.execute("""
            INSERT INTO suppression_ledger(user_public_uuid,request_id)
            SELECT public_uuid,%s FROM user_account WHERE id=%s
        """,(request,user))
        self.pg.execute("""
            UPDATE privacy_request SET status='COMPLETED',executed_at=now(),resolution='Test',
                postgres_done=true,mongo_done=true,files_done=true WHERE id=%s
        """,(request,))
        self.pg.execute("SET CONSTRAINTS ALL IMMEDIATE")
        self.assertEqual(restore_check.unsuppressed_count(self.pg, [account_uuid]), 0)

    def test_consented_purpose_is_historical_evidence(self):
        user=self.account()
        def notice(version, start):
            return self.pg.execute("""
                INSERT INTO legal_document(public_uuid,doc_type,version,url,sha256,effective_from)
                VALUES(%s,'PRIVACY_NOTICE',%s,'https://example.test/aviso',%s,%s) RETURNING id
            """,(uuid.uuid4(),version,"a"*64,start)).fetchone()[0]
        def purpose(document, code, description):
            return self.pg.execute("""
                INSERT INTO processing_purpose(public_uuid,legal_document_id,code,description,purpose_type)
                VALUES(%s,%s,%s,%s,'REQUIRED') RETURNING id
            """,(uuid.uuid4(),document,code,description)).fetchone()[0]
        now=datetime.now(timezone.utc)
        first=notice('t-1',now-timedelta(days=1))
        consented=purpose(first,'ACCOUNT','Synthetic account purpose')
        unconsented=purpose(first,'DRAFT','Synthetic draft purpose')
        consent=self.pg.execute("""
            INSERT INTO consent(user_id,purpose_id,channel,granted_at) VALUES(%s,%s,'SIGNUP',now()) RETURNING id
        """,(user,consented)).fetchone()[0]

        for change in ("description='Changed'","code='RENAMED'","purpose_type='OPTIONAL'",
                       "public_uuid=gen_random_uuid()"):
            with self.assertRaises(psycopg.errors.CheckViolation):
                with self.pg.transaction():
                    self.pg.execute(f"UPDATE processing_purpose SET {change} WHERE id=%s",(consented,))
        self.rejected("DELETE FROM processing_purpose WHERE id=%s",(consented,))
        self.pg.execute("UPDATE processing_purpose SET code=code WHERE id=%s",(consented,))  # Idempotent reruns.

        # A purpose of a notice in force is protected even without consents: a form may have loaded it.
        for statement in ("UPDATE processing_purpose SET description='Corrected' WHERE id=%s",
                          "DELETE FROM processing_purpose WHERE id=%s"):
            with self.assertRaises(psycopg.errors.CheckViolation):
                with self.pg.transaction():
                    self.pg.execute(statement,(unconsented,))

        # A notice that is not in force yet can be corrected while its purposes have no consents.
        draft=notice('t-borrador',now+timedelta(days=30))
        editable=purpose(draft,'DRAFT','Synthetic draft purpose')
        self.pg.execute("UPDATE processing_purpose SET description='Corrected' WHERE id=%s",(editable,))
        self.pg.execute("DELETE FROM processing_purpose WHERE id=%s",(editable,))
        early=purpose(draft,'EARLY','Synthetic purpose consented before the notice starts')
        self.pg.execute("INSERT INTO consent(user_id,purpose_id,channel,granted_at) VALUES(%s,%s,'PROFILE',now())",
                        (user,early))
        with self.assertRaises(psycopg.errors.CheckViolation):
            with self.pg.transaction():
                self.pg.execute("UPDATE processing_purpose SET description='Changed' WHERE id=%s",(early,))

        # A changed purpose is published under a new notice version; the old evidence stays intact.
        self.pg.execute("UPDATE legal_document SET effective_to=%s WHERE id=%s",(now,first))
        second=notice('t-2',now)
        replacement=purpose(second,'ACCOUNT','Synthetic account purpose, revised')
        self.pg.execute("UPDATE consent SET revoked_at=now() WHERE id=%s",(consent,))
        self.pg.execute("""
            INSERT INTO consent(user_id,purpose_id,channel,granted_at) VALUES(%s,%s,'PROFILE',now())
        """,(user,replacement))
        with self.assertRaises(psycopg.errors.CheckViolation):
            with self.pg.transaction():
                self.pg.execute("UPDATE processing_purpose SET description='Changed' WHERE id=%s",(consented,))
        self.assertEqual(self.pg.execute("""
            SELECT d.version,p.description,c.revoked_at IS NOT NULL FROM consent c
            JOIN processing_purpose p ON p.id=c.purpose_id JOIN legal_document d ON d.id=p.legal_document_id
            WHERE c.id=%s
        """,(consent,)).fetchone(),('t-1','Synthetic account purpose',True))

    def test_consent_and_purpose_edit_are_serialized(self):
        import threading, time
        dsn=os.environ["POSTGRES_DSN"]
        edit="UPDATE processing_purpose SET description='Texto editado' WHERE id=%s"
        grant="INSERT INTO consent(user_id,purpose_id,channel,granted_at) VALUES(%s,%s,'SIGNUP',now())"
        with psycopg.connect(dsn,autocommit=True) as setup:
            def fixture():
                # A short window that starts in 3 s: the purpose stays editable (not in force) during
                # the race, so only a consent can reject the edit, and the committed rows stop
                # overlapping any other notice once the window ends (see the wait at the end).
                notice=setup.execute("""
                    INSERT INTO legal_document(public_uuid,doc_type,version,url,sha256,effective_from,effective_to)
                    VALUES(%s,'PRIVACY_NOTICE',%s,'https://example.test/aviso',%s,
                           statement_timestamp()+interval '3 seconds',statement_timestamp()+interval '3.5 seconds')
                    RETURNING id
                """,(uuid.uuid4(),f"c{uuid.uuid4().hex[:8]}","a"*64)).fetchone()[0]
                purpose=setup.execute("""
                    INSERT INTO processing_purpose(public_uuid,legal_document_id,code,description,purpose_type)
                    VALUES(%s,%s,'ACCOUNT','Texto original','REQUIRED') RETURNING id
                """,(uuid.uuid4(),notice)).fetchone()[0]
                user=setup.execute("""
                    INSERT INTO user_account(public_uuid,email,full_name,password_hash,adult_declared_at)
                    VALUES(%s,%s,'Synthetic Test','!synthetic',now()) RETURNING id
                """,(uuid.uuid4(),f"{uuid.uuid4()}@example.test")).fetchone()[0]
                return purpose,user
            def race(first_sql,first_args,second_sql,second_args):
                outcome={}
                with psycopg.connect(dsn) as first,psycopg.connect(dsn) as second:
                    first.execute(first_sql,first_args)
                    def run():
                        try:
                            second.execute(second_sql,second_args); second.commit(); outcome["error"]=None
                        except psycopg.Error as error:
                            second.rollback(); outcome["error"]=error
                    worker=threading.Thread(target=run); worker.start(); time.sleep(1)
                    outcome["blocked"]=worker.is_alive() and setup.execute(
                        "SELECT wait_event_type='Lock' FROM pg_stat_activity WHERE pid=%s",
                        (second.info.backend_pid,)).fetchone()[0]
                    first.commit(); worker.join(timeout=15)
                return outcome
            def state(purpose):
                return setup.execute("""
                    SELECT description,(SELECT count(*) FROM consent WHERE purpose_id=p.id)
                    FROM processing_purpose p WHERE id=%s""",(purpose,)).fetchone()

            purpose,user=fixture()  # The consent starts first: the edit waits and is then rejected.
            outcome=race(grant,(user,purpose),edit,(purpose,))
            self.assertTrue(outcome["blocked"])
            self.assertIsInstance(outcome["error"],psycopg.errors.CheckViolation)
            self.assertEqual(state(purpose),("Texto original",1))

            purpose,user=fixture()  # The edit starts first: the consent waits for the committed text.
            outcome=race(edit,(purpose,),grant,(user,purpose))
            self.assertTrue(outcome["blocked"])
            self.assertIsNone(outcome["error"])
            self.assertEqual(state(purpose),("Texto editado",1))
            with self.assertRaises(psycopg.errors.CheckViolation):
                setup.execute("UPDATE processing_purpose SET description='Otra' WHERE id=%s",(purpose,))
            setup.execute("UPDATE consent SET revoked_at=now() WHERE user_id=%s AND purpose_id=%s",(user,purpose))
            with self.assertRaises(psycopg.errors.CheckViolation):
                setup.execute("UPDATE consent SET revoked_at=now() WHERE user_id=%s AND purpose_id=%s",(user,purpose))

            # Let the committed short windows end so they do not overlap the seeded notice later.
            while setup.execute("""
                SELECT EXISTS (SELECT 1 FROM legal_document
                                WHERE version LIKE 'c%%' AND effective_to > statement_timestamp())
            """).fetchone()[0]:
                time.sleep(0.25)

        # The application role keeps the privilege the row lock needs.
        notice=self.pg.execute("""
            INSERT INTO legal_document(public_uuid,doc_type,version,url,sha256,effective_from,effective_to)
            VALUES(%s,'PRIVACY_NOTICE','app-role','https://example.test/aviso',%s,'2020-01-01','2020-01-02') RETURNING id
        """,(uuid.uuid4(),"a"*64)).fetchone()[0]
        purpose=self.pg.execute("""
            INSERT INTO processing_purpose(public_uuid,legal_document_id,code,description,purpose_type)
            VALUES(%s,%s,'ACCOUNT','App role','REQUIRED') RETURNING id""",(uuid.uuid4(),notice)).fetchone()[0]
        user=self.account()
        self.pg.execute("SET LOCAL ROLE legalcode_app")
        self.pg.execute(grant,(user,purpose))

    def test_registration_seed_is_idempotent(self):
        sql=(ROOT/"postgres/seeds/003_registration_documents.sql").read_text(encoding="utf-8")
        body=sql[sql.index("BEGIN;")+len("BEGIN;"):sql.rindex("COMMIT;")]  # Keep the test transaction open.
        for _ in range(2):
            self.pg.execute(body)
        self.assertEqual(self.pg.execute("""
            SELECT doc_type,version,url FROM legal_document
            WHERE public_uuid IN ('50000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000002')
            ORDER BY doc_type
        """).fetchall(),[('PRIVACY_NOTICE','1.2','https://legalcode.upchiapas.edu.mx/privacidad'),
                         ('TERMS','1.0','https://example.test/legalcode/terminos/1.0')])
        purposes=self.pg.execute("""
            SELECT p.purpose_type,p.code FROM processing_purpose p JOIN legal_document d ON d.id=p.legal_document_id
            WHERE d.doc_type='PRIVACY_NOTICE' AND d.version='1.2' ORDER BY p.purpose_type DESC,p.public_uuid
        """).fetchall()
        self.assertEqual(purposes,[
            ('REQUIRED','ACCOUNT'),('REQUIRED','PLATFORM_ACCESS'),('REQUIRED','TEACHER_EVALUATION'),
            ('REQUIRED','COMPLIANCE_REPORTS'),('REQUIRED','ARCO_REQUESTS'),
            ('OPTIONAL','SURVEYS'),('OPTIONAL','GROUP_BADGES'),
        ])  # Aggregate statistics stay out until its consent model is decided.

    def test_registration_seed_stops_on_overlapping_validity(self):
        sql=(ROOT/"postgres/seeds/003_registration_documents.sql").read_text(encoding="utf-8")
        body=sql[sql.index("BEGIN;")+len("BEGIN;"):sql.rindex("COMMIT;")]
        seeded="""
            SELECT (SELECT count(*) FROM legal_document WHERE public_uuid::text LIKE '50000000-%%'),
                   (SELECT count(*) FROM processing_purpose WHERE public_uuid::text LIKE '50000000-%%')
        """
        snapshot="SELECT doc_type,version,effective_from,effective_to FROM legal_document ORDER BY doc_type,version"
        def document(doc_type,version,start,end=None):
            return self.pg.execute("""
                INSERT INTO legal_document(public_uuid,doc_type,version,url,sha256,effective_from,effective_to)
                VALUES(%s,%s,%s,'https://example.test/doc',%s,%s,%s) RETURNING id
            """,(uuid.uuid4(),doc_type,version,"a"*64,start,end)).fetchone()[0]
        def stopped(*fragments):
            before=self.pg.execute(snapshot).fetchall()
            with self.assertRaises(psycopg.errors.CheckViolation) as raised:
                with self.pg.transaction():
                    self.pg.execute(body)
            message=str(raised.exception)
            self.assertIn("vigencias superpuestas del mismo tipo",message)
            for fragment in fragments:
                self.assertIn(fragment,message)
            self.assertEqual(self.pg.execute(snapshot).fetchall(),before)  # Nothing partial.
        now=datetime.now(timezone.utc)

        current=document('PRIVACY_NOTICE','otra',now-timedelta(days=1))
        stopped("PRIVACY_NOTICE 1.2 [","(semilla) se superpone con PRIVACY_NOTICE otra [")
        self.assertEqual(self.pg.execute(seeded).fetchone(),(0,0))

        # A version that only takes effect in the future also overlaps the open-ended seed version.
        self.pg.execute("UPDATE legal_document SET effective_to=now() WHERE id=%s",(current,))
        future=document('PRIVACY_NOTICE','futura',now+timedelta(days=30))
        stopped("se superpone con PRIVACY_NOTICE futura [")
        self.assertEqual(self.pg.execute(seeded).fetchone(),(0,0))

        # Without overlaps (the closed one ended already) it loads, and a rerun is a no-op.
        self.pg.execute("DELETE FROM legal_document WHERE id=%s",(future,))
        self.pg.execute(body)
        loaded=self.pg.execute(snapshot).fetchall()
        self.pg.execute(body)
        self.assertEqual(self.pg.execute(snapshot).fetchall(),loaded)
        self.assertEqual(self.pg.execute(seeded).fetchone(),(2,7))

        # A future version added after loading is reported, and nothing changes.
        start=now+timedelta(days=10)
        document('TERMS','siguiente',start)
        stopped("TERMS 1.0 [","se superpone con TERMS siguiente [")

        # Contiguous intervals are accepted: the seeded version ends when the next one starts.
        self.pg.execute("UPDATE legal_document SET effective_to=%s WHERE doc_type='TERMS' AND version='1.0'",(start,))
        before=self.pg.execute(snapshot).fetchall()
        self.pg.execute(body)
        self.assertEqual(self.pg.execute(snapshot).fetchall(),before)
        self.assertEqual(self.pg.execute(seeded).fetchone(),(2,7))

    def test_mongo_strict_and_checksum(self):
        now=datetime.now(timezone.utc)
        event={"event_uuid":uuid.uuid4(),"event_type":"test.event","processed_at":now,"expires_at":now+timedelta(days=7)}
        self.mongo.processed_events.insert_one(event)
        with self.assertRaises(DuplicateKeyError):
            self.mongo.processed_events.insert_one({k:v for k,v in event.items() if k!="_id"})
        for bad in ({"email":"private@example.test"}, {"expires_at":"wrong type"}):
            changed={**event,**bad,"event_uuid":uuid.uuid4()}
            changed.pop("_id",None)
            with self.assertRaises(WriteError):
                self.mongo.processed_events.insert_one(changed)
        _,_,_,revisions,_=self.fixture()
        doc=self.mongo.exercise_versions.find_one({"revision_uuid":revisions[0]})
        self.assertNotIn("answer_spec", documents.public_exercise(doc))
        self.assertNotIn("feedback", documents.public_exercise(doc))
        initial_issues=documents.reconcile(self.pg,self.mongo)
        self.assertFalse(any(issue["revision_uuid"]==str(revisions[0]) for issue in initial_issues))
        changed=copy.deepcopy(doc)
        changed["prompt"]="Tampered"
        with self.assertRaises(ValueError):
            documents.validate_semantics(changed,"exercise_versions")
        self.assertTrue(any(issue["issue"]=="MISSING_DOCUMENT" for issue in documents.reconcile(self.pg,self.mongo)))

    def test_audit_owner_snapshot_and_import(self):
        _,_,_,_,source_id=self.fixture()
        owner=self.account()
        other=self.account()
        project=self.pg.execute("""
            INSERT INTO software_project(public_uuid,owner_user_id,name,project_type)
            VALUES(%s,%s,'Synthetic project','WEB') RETURNING id
        """,(uuid.uuid4(),owner)).fetchone()[0]
        template=uuid.uuid4()
        self.pg.execute("""
            INSERT INTO document_revision_registry(revision_uuid,entity_uuid,entity_type,mongo_collection,
                mongo_document_id,revision_no,schema_version,checksum)
            VALUES(%s,%s,'AUDIT_TEMPLATE','audit_template_versions',%s,1,1,%s)
        """,(template,uuid.uuid4(),str(ObjectId()),"e"*64))
        self.pg.execute("INSERT INTO revision_legal_basis VALUES(%s,%s,true)",(template,source_id))
        self.pg.execute("UPDATE document_revision_registry SET status='PUBLISHED' WHERE revision_uuid=%s",(template,))
        self.rejected("""
            INSERT INTO audit_run(public_uuid,project_id,initiated_by,template_revision_uuid)
            VALUES(%s,%s,%s,%s)
        """,(uuid.uuid4(),project,other,template))
        run_uuid=uuid.uuid4()
        run=self.pg.execute("""
            INSERT INTO audit_run(public_uuid,project_id,initiated_by,template_revision_uuid)
            VALUES(%s,%s,%s,%s) RETURNING id
        """,(run_uuid,project,owner,template)).fetchone()[0]
        self.rejected("UPDATE audit_run SET status='COMPLETED' WHERE id=%s",(run,))
        snapshot=uuid.uuid4()
        self.pg.execute("""
            INSERT INTO document_revision_registry(revision_uuid,entity_uuid,entity_type,mongo_collection,
                mongo_document_id,revision_no,schema_version,checksum,status)
            VALUES(%s,%s,'AUDIT_SNAPSHOT','audit_run_snapshots',%s,1,1,%s,'PUBLISHED')
        """,(snapshot,run_uuid,str(ObjectId()),"f"*64))
        self.pg.execute("""
            UPDATE audit_run SET status='COMPLETED',snapshot_revision_uuid=%s,snapshot_checksum=%s,
                rcn_folio='RCN-2026-001',global_status='COMPLIANT',compliance_score=100,
                compliant_count=1,completed_at=now() WHERE id=%s
        """,(snapshot,"f"*64,run))
        self.rejected("UPDATE audit_run SET compliant_count=2 WHERE id=%s",(run,))
        self.rejected("""
            INSERT INTO import_batch(public_uuid,content_type,format,file_name,file_sha256,status,
                total_rows,error_rows,uploaded_by,finished_at)
            VALUES(%s,'EXERCISE','CSV','test.csv',%s,'APPLIED',2,1,%s,now())
        """,(uuid.uuid4(),"a"*64,owner))

    def test_all_document_schemas_and_semantics(self):
        now=datetime.now(timezone.utc)
        common={"revision_uuid":uuid.uuid4(),"revision":1,"schema_version":1,"status":"DRAFT",
                "created_at":now,"checksum":"a"*64}
        basis=[{"source_uuid":uuid.uuid4(),"revision":1,"is_primary":True}]
        examples={
            "level_manifests":dict(manifest_uuid=uuid.uuid4(),course_uuid=uuid.uuid4(),level_uuid=uuid.uuid4(),
                course_version=1,level_revision=1,exercise_revisions=[uuid.uuid4() for _ in range(10)],
                intro_blocks=[],published_by=uuid.uuid4()),
            "course_publications":dict(publication_uuid=uuid.uuid4(),course_uuid=uuid.uuid4(),course_version=1,
                level_manifest_uuids=[uuid.uuid4()],glossary_revision_uuids=[],
                mastery_pool=[uuid.uuid4() for _ in range(40)],
                grading={"activities_weight":40,"exam_weight":60,"mastery_size":20}),
            "glossary_entry_versions":dict(entry_uuid=uuid.uuid4(),term="Test",synonyms=[],definition="Synthetic",legal_basis=basis),
            "audit_template_versions":dict(template_uuid=uuid.uuid4(),version=1,project_type="WEB",
                legal_basis=basis,effective_from=now,questions=[{"id":"q1","position":1,"text":"Test",
                    "options":[{"id":str(i),"text":"Test","result_status":"COMPLIANT",
                                "observation":"Test","recommendation":"Test","legal_basis":basis} for i in range(2)]}]),
            "audit_run_snapshots":dict(run_uuid=uuid.uuid4(),project_uuid=uuid.uuid4(),owner_user_uuid=uuid.uuid4(),
                template_uuid=uuid.uuid4(),template_version=1,project_snapshot={"name":"Test","project_type":"WEB","description":""},
                answers=[{"question_id":"q1","option_id":"a","origin":"MANUAL"}],
                findings=[{"question_id":"q1","result_status":"COMPLIANT","observation":"Test","recommendation":"Test","legal_basis":basis}],
                summary={"global_status":"COMPLIANT","compliant_count":1,"warning_count":0,
                         "non_compliant_count":0,"compliance_score":100,"extractor_version":"NONE"},
                completed_at=now),
        }
        for name, extra in examples.items():
            doc={**common,**extra,"revision_uuid":uuid.uuid4()}
            doc["checksum"]=documents.checksum(doc)
            documents.validate_semantics(doc,name)
            self.mongo[name].insert_one(doc)
            bad={**doc,"revision_uuid":uuid.uuid4(),"private_email":"x@example.test"}
            bad.pop("_id",None)
            with self.subTest(collection=name), self.assertRaises(WriteError):
                self.mongo[name].insert_one(bad)
        snapshot_owner = examples["audit_run_snapshots"]["owner_user_uuid"]
        with tempfile.TemporaryDirectory() as directory:
            ledger = Path(directory) / "ledger.json"
            for target, expected in [(snapshot_owner, 1), (uuid.uuid4(), 0)]:
                raw = json.dumps([str(target)]).encode()
                ledger.write_bytes(raw)
                result = subprocess.run(
                    [
                        sys.executable,
                        str(ROOT / "postgres/maintenance/verify_restored_mongo.py"),
                        str(ledger), "--sha256", hashlib.sha256(raw).hexdigest(),
                        "--database", self.mongo_name,
                    ],
                    capture_output=True, text=True, timeout=15,
                )
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                self.assertNotIn(str(target), result.stdout)
        self.assertEqual(
            self.mongo.audit_run_snapshots.count_documents({"owner_user_uuid": snapshot_owner}), 1
        )
        template={**common,**examples["audit_template_versions"]}
        template["questions"][0]["show_if"]=[{"question_id":"q1","option_id":"0"}]
        template["checksum"]=documents.checksum(template)
        with self.assertRaises(ValueError):
            documents.validate_semantics(template,"audit_template_versions")

    def test_four_exercise_types(self):
        now=datetime.now(timezone.utc)
        common={"revision":1,"schema_version":1,"status":"DRAFT","created_at":now,
                "course_uuid":uuid.uuid4(),"prompt":"Synthetic","difficulty":"BASIC",
                "feedback":{"correct":"Correct","incorrect":"Try again"},
                "legal_basis":[{"source_uuid":uuid.uuid4(),"revision":1,"is_primary":True}]}
        variants=[
            ("MULTIPLE_CHOICE",{"options":[{"id":"a","text":"A"},{"id":"b","text":"B"}]},{"option_id":"a"}),
            ("TRUE_FALSE",{},{"value":True}),
            ("FILL_BLANK",{"template":"Test ___"},{"accepted":["answer"],"case_sensitive":False,"accent_sensitive":False}),
            ("MATCHING",{"left":[{"id":"a","text":"A"},{"id":"b","text":"B"}],
                         "right":[{"id":"1","text":"One"},{"id":"2","text":"Two"}]},
                        {"pairs":[{"left_id":"a","right_id":"1"},{"left_id":"b","right_id":"2"}]}),
        ]
        for kind,interaction,answer in variants:
            doc={**common,"exercise_uuid":uuid.uuid4(),"revision_uuid":uuid.uuid4(),"type":kind,
                 "interaction":interaction,"answer_spec":answer}
            doc["checksum"]=documents.checksum(doc)
            documents.validate_semantics(doc,"exercise_versions")
            self.mongo.exercise_versions.insert_one(doc)
        bad={**common,"exercise_uuid":uuid.uuid4(),"revision_uuid":uuid.uuid4(),
             "type":"MULTIPLE_CHOICE","interaction":variants[0][1],"answer_spec":{"option_id":"unknown"}}
        bad["checksum"]=documents.checksum(bad)
        with self.assertRaises(ValueError):
            documents.validate_semantics(bad,"exercise_versions")


if __name__=="__main__":
    unittest.main(verbosity=2)
