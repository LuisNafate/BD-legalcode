BEGIN;

CREATE FUNCTION pg_temp.expect_error(test_name text, statement text, expected_state text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE statement;
    RAISE EXCEPTION 'Test % accepted invalid data', test_name;
EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE <> expected_state THEN
        RAISE;
    END IF;
    RAISE NOTICE 'PASS: %', test_name;
END;
$$;

INSERT INTO user_account (id, public_uuid, email, full_name, password_hash, adult_declared_at)
VALUES (1001, '00000000-0000-4000-8000-000000000001', 'student@example.test', 'Test Student', '!test-unusable-1', now()),
       (1002, '00000000-0000-4000-8000-000000000002', 'other@example.test', 'Test Other', '!test-unusable-2', now());

INSERT INTO auth_identity (user_id, provider, provider_subject)
VALUES (1001, 'GOOGLE', 'test-google-subject');
INSERT INTO user_role (user_id, role_id) SELECT 1001, id FROM role WHERE code = 'USER';
INSERT INTO legal_document (id, public_uuid, doc_type, version, url, sha256, effective_from)
VALUES (101, '00000000-0000-4000-8000-000000000101', 'TERMS', 'test', 'https://example.test/terms', repeat('a', 64), now()),
       (102, '00000000-0000-4000-8000-000000000102', 'PRIVACY_NOTICE', 'test', 'https://example.test/privacy', repeat('b', 64), now());
INSERT INTO processing_purpose (id, public_uuid, legal_document_id, code, description, purpose_type)
VALUES (101, '00000000-0000-4000-8000-000000000201', 102, 'ACCOUNT', 'Test required purpose', 'REQUIRED');
INSERT INTO document_acceptance (user_id, legal_document_id, accepted_at)
VALUES (1001, 101, now());
INSERT INTO consent (user_id, purpose_id, channel, granted_at)
VALUES (1001, 101, 'SIGNUP', now());

SELECT pg_temp.expect_error('case-insensitive email uniqueness',
    $$UPDATE user_account SET email = 'STUDENT@example.test' WHERE id = 1002$$, '23505');
SELECT pg_temp.expect_error('unique public UUID',
    $$UPDATE user_account SET public_uuid = '00000000-0000-4000-8000-000000000001' WHERE id = 1002$$, '23505');
SELECT pg_temp.expect_error('adult declaration required',
    $$UPDATE user_account SET adult_declared_at = NULL WHERE id = 1001$$, '23502');
SELECT pg_temp.expect_error('password marker or hash is required',
    $$UPDATE user_account SET password_hash = NULL WHERE id = 1001$$, '23502');
SELECT pg_temp.expect_error('email required before anonymization',
    $$UPDATE user_account SET email = NULL WHERE id = 1002$$, '23514');
SELECT pg_temp.expect_error('anonymization requires removing email',
    $$UPDATE user_account SET status = 'ANONYMIZED' WHERE id = 1002$$, '23514');
SELECT pg_temp.expect_error('nonnegative login counter',
    $$UPDATE user_account SET failed_login_count = -1 WHERE id = 1001$$, '23514');
SELECT pg_temp.expect_error('pending deletion requires scheduled date',
    $$UPDATE user_account SET status = 'PENDING_DELETION' WHERE id = 1001$$, '23514');
SELECT pg_temp.expect_error('OAuth identity cannot belong to two users',
    $$INSERT INTO auth_identity (user_id, provider, provider_subject) VALUES (1002, 'GOOGLE', 'test-google-subject')$$, '23505');
SELECT pg_temp.expect_error('role assignment is unique',
    $$INSERT INTO user_role (user_id, role_id) VALUES (1001, 1)$$, '23505');
SELECT pg_temp.expect_error('role must exist',
    $$INSERT INTO user_role (user_id, role_id) VALUES (1001, 99)$$, '23503');
SELECT pg_temp.expect_error('document version is unique within its type',
    $$INSERT INTO legal_document (public_uuid, doc_type, version, url, sha256, effective_from)
      VALUES ('00000000-0000-4000-8000-000000000103', 'TERMS', 'test',
              'https://example.test/other', repeat('c', 64), now())$$, '23505');
SELECT pg_temp.expect_error('document public UUID must be unique',
    $$INSERT INTO legal_document (public_uuid, doc_type, version, url, sha256, effective_from)
      VALUES ('00000000-0000-4000-8000-000000000101', 'TERMS', 'test-other',
              'https://example.test/other', repeat('c', 64), now())$$, '23505');
SELECT pg_temp.expect_error('purpose public UUID is required',
    $$UPDATE processing_purpose SET public_uuid = NULL WHERE id = 101$$, '23502');
SELECT pg_temp.expect_error('purpose public UUID must be unique',
    $$INSERT INTO processing_purpose (public_uuid, legal_document_id, code, description, purpose_type)
      VALUES ('00000000-0000-4000-8000-000000000201', 102, 'SURVEYS', 'Test surveys', 'OPTIONAL')$$, '23505');
SELECT pg_temp.expect_error('document checksum must be hexadecimal SHA-256',
    $$UPDATE legal_document SET sha256 = repeat('z', 64) WHERE id = 101$$, '23514');
SELECT pg_temp.expect_error('validity interval must be ordered',
    $$UPDATE legal_document SET effective_to = effective_from WHERE id = 101$$, '23514');
SELECT pg_temp.expect_error('purpose belongs to privacy notice',
    $$UPDATE processing_purpose SET legal_document_id = 101 WHERE id = 101$$, '23503');
SELECT pg_temp.expect_error('acceptance belongs to terms',
    $$INSERT INTO document_acceptance VALUES (1001, 102, DEFAULT, now())$$, '23503');
SELECT pg_temp.expect_error('duplicate acceptance',
    $$INSERT INTO document_acceptance (user_id, legal_document_id, accepted_at)
      VALUES (1001, 101, now())$$, '23505');
SELECT pg_temp.expect_error('one active consent per purpose',
    $$INSERT INTO consent (user_id, purpose_id, channel, granted_at)
      VALUES (1001, 101, 'PROFILE', now())$$, '23505');
SELECT pg_temp.expect_error('consent cannot be revoked before it was granted',
    $$UPDATE consent SET revoked_at = granted_at - interval '1 second' WHERE user_id = 1001$$, '23514');
SELECT pg_temp.expect_error('referenced evidence blocks account deletion',
    $$DELETE FROM user_account WHERE id = 1001$$, '23503');

UPDATE consent SET revoked_at = now() WHERE user_id = 1001;
INSERT INTO consent (user_id, purpose_id, channel, granted_at)
VALUES (1001, 101, 'PROFILE', now());
UPDATE user_account SET email = NULL, status = 'ANONYMIZED' WHERE id = 1002;

DO $$
BEGIN
    IF (SELECT count(*) FROM consent WHERE user_id = 1001 AND purpose_id = 101) <> 2
        OR (SELECT count(*) FROM consent WHERE user_id = 1001 AND purpose_id = 101 AND revoked_at IS NULL) <> 1
    THEN
        RAISE EXCEPTION 'Consent history was not preserved';
    END IF;
    RAISE NOTICE 'PASS: consent can be granted again while preserving history';
END;
$$;

ROLLBACK;
