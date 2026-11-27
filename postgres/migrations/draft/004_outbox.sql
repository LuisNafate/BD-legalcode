BEGIN;

CREATE TABLE outbox_event (
    event_uuid uuid PRIMARY KEY,
    event_type varchar(100) NOT NULL CHECK (btrim(event_type) <> ''),
    aggregate_uuid uuid NOT NULL,
    payload jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(payload) = 'object'),
    status varchar(15) NOT NULL DEFAULT 'PENDING',
    attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count BETWEEN 0 AND 5),
    next_attempt_at timestamptz DEFAULT statement_timestamp(),
    lease_uuid uuid,
    last_error text CHECK (last_error ~ '^[A-Z][A-Z0-9_]{0,63}$'),
    created_at timestamptz NOT NULL DEFAULT statement_timestamp(),
    CONSTRAINT outbox_event_state_ck CHECK (
        (status = 'PENDING' AND next_attempt_at IS NOT NULL AND lease_uuid IS NULL AND attempt_count < 5)
        OR (status = 'PROCESSING' AND next_attempt_at IS NOT NULL AND lease_uuid IS NOT NULL AND attempt_count > 0)
        OR (status IN ('SENT', 'DEAD') AND next_attempt_at IS NULL AND lease_uuid IS NULL AND attempt_count > 0)
    ),
    CONSTRAINT outbox_verification_payload_ck CHECK (
        event_type <> 'identity.registration.email_verification_requested'
        OR payload = '{}'::jsonb
    )
);

CREATE UNIQUE INDEX outbox_initial_verification_once_idx
    ON outbox_event (aggregate_uuid)
    WHERE event_type = 'identity.registration.email_verification_requested';

CREATE INDEX outbox_dispatch_idx
    ON outbox_event (event_type, next_attempt_at, event_uuid)
    WHERE status IN ('PENDING', 'PROCESSING');

CREATE FUNCTION claim_outbox_event(requested_type text)
RETURNS SETOF outbox_event LANGUAGE sql AS $$
    WITH candidate AS (
        SELECT event_uuid
        FROM outbox_event
        WHERE event_type = requested_type
          AND status IN ('PENDING', 'PROCESSING')
          AND next_attempt_at <= statement_timestamp()
        ORDER BY next_attempt_at, event_uuid
        LIMIT 1
        FOR UPDATE SKIP LOCKED
    ),
    claimed AS (
        UPDATE outbox_event AS event
        SET status = CASE WHEN attempt_count = 5 THEN 'DEAD' ELSE 'PROCESSING' END,
            next_attempt_at = CASE WHEN attempt_count < 5 THEN statement_timestamp() + interval '5 minutes' END,
            lease_uuid = CASE WHEN attempt_count < 5 THEN gen_random_uuid() END,
            last_error = CASE WHEN attempt_count = 5 THEN 'LEASE_EXPIRED' ELSE last_error END,
            attempt_count = least(attempt_count + 1, 5)
        FROM candidate
        WHERE event.event_uuid = candidate.event_uuid
        RETURNING event.*
    )
    SELECT * FROM claimed WHERE status = 'PROCESSING';
$$;

CREATE FUNCTION finish_outbox_event(
    claimed_event_uuid uuid, claimed_lease_uuid uuid, succeeded boolean, error_code text DEFAULT NULL
) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
    IF succeeded IS NULL OR (succeeded AND error_code IS NOT NULL)
        OR (NOT succeeded AND error_code IS NULL) THEN
        RAISE EXCEPTION 'Provide an error code only for a failed attempt' USING ERRCODE = '22023';
    END IF;

    UPDATE outbox_event
    SET status = CASE WHEN succeeded THEN 'SENT' WHEN attempt_count = 5 THEN 'DEAD' ELSE 'PENDING' END,
        next_attempt_at = CASE WHEN NOT succeeded AND attempt_count < 5
            THEN statement_timestamp() + interval '1 minute' * (1 << (attempt_count - 1)) END,
        lease_uuid = NULL,
        last_error = error_code
    WHERE event_uuid = claimed_event_uuid AND lease_uuid = claimed_lease_uuid
      AND status = 'PROCESSING' AND next_attempt_at > statement_timestamp();

    RETURN FOUND;
END;
$$;

COMMIT;
