WITH expired AS (
    SELECT scope, key_hash
    FROM idempotency_record
    WHERE expires_at <= statement_timestamp()
    ORDER BY expires_at, scope, key_hash
    LIMIT 1000
    FOR UPDATE SKIP LOCKED
)
DELETE FROM idempotency_record AS record
USING expired
WHERE record.scope = expired.scope AND record.key_hash = expired.key_hash;
