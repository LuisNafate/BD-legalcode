BEGIN;

CREATE TABLE idempotency_record (
    scope varchar(100) NOT NULL CHECK (scope ~ '^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$'),
    key_hash bytea NOT NULL CHECK (octet_length(key_hash) = 32),
    request_hmac bytea NOT NULL CHECK (octet_length(request_hmac) = 32),
    hmac_key_version smallint NOT NULL CHECK (hmac_key_version > 0),
    status varchar(10) NOT NULL DEFAULT 'PROCESSING',
    resource_public_uuid uuid,
    http_status smallint,
    error_code varchar(64) CHECK (error_code ~ '^[A-Z][A-Z0-9_]*$'),
    created_at timestamptz NOT NULL DEFAULT statement_timestamp(),
    expires_at timestamptz NOT NULL DEFAULT (statement_timestamp() + interval '168 hours'),
    PRIMARY KEY (scope, key_hash),
    CHECK (expires_at > created_at),
    CONSTRAINT idempotency_record_outcome_ck CHECK (
        (status = 'PROCESSING' AND resource_public_uuid IS NULL
            AND http_status IS NULL AND error_code IS NULL)
        OR
        (status = 'COMPLETED' AND resource_public_uuid IS NOT NULL
            AND http_status IS NOT NULL AND http_status BETWEEN 200 AND 299
            AND error_code IS NULL)
        OR
        (status = 'FAILED' AND resource_public_uuid IS NULL
            AND http_status IS NOT NULL AND http_status BETWEEN 400 AND 499
            AND error_code IS NOT NULL)
    )
);

CREATE INDEX idempotency_record_expiry_idx
    ON idempotency_record (expires_at, scope, key_hash);

COMMIT;
