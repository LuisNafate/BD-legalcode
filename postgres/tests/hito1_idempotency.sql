BEGIN;

CREATE TEMP TABLE test_outbox (event_uuid uuid PRIMARY KEY);

DO $$
DECLARE
    registration_scope constant text := 'identity.registration';
    key_a constant bytea := decode(repeat('01', 32), 'hex');
    key_b constant bytea := decode(repeat('02', 32), 'hex');
    request_a constant bytea := decode(repeat('03', 32), 'hex');
    request_b constant bytea := decode(repeat('04', 32), 'hex');
    account_uuid constant uuid := '00000000-0000-4000-8000-000000000111';
    row_data idempotency_record%ROWTYPE;
BEGIN
    INSERT INTO idempotency_record (scope, key_hash, request_hmac, hmac_key_version)
    VALUES (registration_scope, key_a, request_a, 1) RETURNING * INTO row_data;
    IF row_data.expires_at - row_data.created_at <> interval '168 hours'
        OR row_data.status <> 'PROCESSING' THEN
        RAISE EXCEPTION 'Invalid defaults';
    END IF;

    BEGIN
        INSERT INTO idempotency_record (scope, key_hash, request_hmac, hmac_key_version)
        VALUES (registration_scope, key_a, request_b, 1);
        RAISE EXCEPTION 'Duplicate scope and key accepted';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;

    INSERT INTO idempotency_record (scope, key_hash, request_hmac, hmac_key_version)
    VALUES ('other.operation', key_a, request_b, 1);

    BEGIN
        UPDATE idempotency_record SET status = 'COMPLETED'
        WHERE scope = registration_scope AND key_hash = key_a;
        RAISE EXCEPTION 'Completion without result accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    BEGIN
        UPDATE idempotency_record SET status = 'FAILED', http_status = 500, error_code = 'TEST_ERROR'
        WHERE scope = registration_scope AND key_hash = key_a;
        RAISE EXCEPTION 'Transient failure accepted as a durable response';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    BEGIN
        UPDATE idempotency_record SET request_hmac = decode('FF', 'hex')
        WHERE scope = registration_scope AND key_hash = key_a;
        RAISE EXCEPTION 'Wrong HMAC length accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    UPDATE idempotency_record
    SET status = 'COMPLETED', http_status = 201, resource_public_uuid = account_uuid
    WHERE scope = registration_scope AND key_hash = key_a;

    SELECT * INTO STRICT row_data FROM idempotency_record
    WHERE scope = registration_scope AND key_hash = key_a;
    IF row_data.request_hmac <> request_a OR row_data.request_hmac = request_b
        OR row_data.http_status <> 201 OR row_data.resource_public_uuid <> account_uuid THEN
        RAISE EXCEPTION 'Replay result or mismatch fingerprint incorrect';
    END IF;

    BEGIN
        INSERT INTO idempotency_record (scope, key_hash, request_hmac, hmac_key_version)
        VALUES (registration_scope, key_b, request_a, 1);
        INSERT INTO user_account (public_uuid, email, full_name, password_hash, adult_declared_at)
        VALUES (account_uuid, 'registration@example.test', 'Test', '!test-unusable', now());
        INSERT INTO test_outbox VALUES (account_uuid);
        RAISE EXCEPTION USING ERRCODE = 'LC001', MESSAGE = 'Simulated failure after outbox insertion';
    EXCEPTION WHEN SQLSTATE 'LC001' THEN NULL;
    END;

    IF EXISTS (SELECT 1 FROM user_account WHERE public_uuid = account_uuid)
        OR EXISTS (SELECT 1 FROM test_outbox)
        OR EXISTS (SELECT 1 FROM idempotency_record WHERE scope = registration_scope AND key_hash = key_b) THEN
        RAISE EXCEPTION 'Registration failed to roll back atomically';
    END IF;
END;
$$;

INSERT INTO idempotency_record
    (scope, key_hash, request_hmac, hmac_key_version, status, http_status, error_code, created_at, expires_at)
VALUES ('identity.registration', decode(repeat('05', 32), 'hex'), decode(repeat('06', 32), 'hex'),
    1, 'FAILED', 422, 'VALIDATION_ERROR', now() - interval '169 hours', now() - interval '1 hour');

\ir ../maintenance/purge_expired_idempotency.sql

DO $$
BEGIN
    IF (SELECT count(*) FROM idempotency_record) <> 2
        OR EXISTS (SELECT 1 FROM idempotency_record WHERE expires_at <= statement_timestamp()) THEN
        RAISE EXCEPTION 'Expiry cleanup removed a live record or missed an expired one';
    END IF;
    RAISE NOTICE 'PASS: idempotency constraints, replay data, rollback, expiry cleanup';
END;
$$;

ROLLBACK;
