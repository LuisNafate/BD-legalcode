BEGIN;

DO $$
DECLARE
    verification constant text := 'identity.registration.email_verification_requested';
    account_uuid constant uuid := gen_random_uuid();
    event_uuid_value constant uuid := gen_random_uuid();
    event_row outbox_event%ROWTYPE;
    stale_lease uuid;
    attempt integer;
BEGIN
    INSERT INTO outbox_event (event_uuid, event_type, aggregate_uuid)
    VALUES (event_uuid_value, verification, account_uuid);

    BEGIN
        INSERT INTO outbox_event (event_uuid, event_type, aggregate_uuid)
        VALUES (gen_random_uuid(), verification, account_uuid);
        RAISE EXCEPTION 'Duplicate verification accepted';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;

    BEGIN
        INSERT INTO outbox_event (event_uuid, event_type, aggregate_uuid, payload)
        VALUES (gen_random_uuid(), verification, gen_random_uuid(), '{"token":"synthetic"}');
        RAISE EXCEPTION 'Verification payload accepted a token';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    IF EXISTS (SELECT 1 FROM claim_outbox_event('other.operation')) THEN
        RAISE EXCEPTION 'Wrong worker type claimed an event';
    END IF;

    SELECT * INTO STRICT event_row FROM claim_outbox_event(verification);
    IF event_row.attempt_count <> 1 OR EXISTS (SELECT 1 FROM claim_outbox_event(verification)) THEN
        RAISE EXCEPTION 'A live lease must prevent a second claim';
    END IF;

    stale_lease := event_row.lease_uuid;
    UPDATE outbox_event SET next_attempt_at = statement_timestamp() WHERE event_uuid = event_uuid_value;
    SELECT * INTO STRICT event_row FROM claim_outbox_event(verification);
    IF event_row.attempt_count <> 2 OR finish_outbox_event(event_uuid_value, stale_lease, true) THEN
        RAISE EXCEPTION 'An expired worker can close a reassigned event';
    END IF;

    IF NOT finish_outbox_event(event_uuid_value, event_row.lease_uuid, false, 'PROVIDER_UNAVAILABLE')
        OR EXISTS (SELECT 1 FROM claim_outbox_event(verification)) THEN
        RAISE EXCEPTION 'Failure should schedule a delayed retry';
    END IF;

    FOR attempt IN 3..5 LOOP
        UPDATE outbox_event SET next_attempt_at = statement_timestamp() WHERE event_uuid = event_uuid_value;
        SELECT * INTO STRICT event_row FROM claim_outbox_event(verification);
        IF event_row.attempt_count <> attempt THEN
            RAISE EXCEPTION 'Unexpected attempt count';
        END IF;
    END LOOP;

    UPDATE outbox_event SET next_attempt_at = statement_timestamp() WHERE event_uuid = event_uuid_value;
    IF EXISTS (SELECT 1 FROM claim_outbox_event(verification)) THEN
        RAISE EXCEPTION 'Exhausted abandoned event should not be leased again';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM outbox_event WHERE event_uuid = event_uuid_value
                   AND status = 'DEAD' AND last_error = 'LEASE_EXPIRED') THEN
        RAISE EXCEPTION 'Exhausted abandoned event should become DEAD';
    END IF;

    INSERT INTO outbox_event (event_uuid, event_type, aggregate_uuid)
    VALUES (gen_random_uuid(), verification, gen_random_uuid());
    SELECT * INTO STRICT event_row FROM claim_outbox_event(verification);
    IF NOT finish_outbox_event(event_row.event_uuid, event_row.lease_uuid, true) THEN
        RAISE EXCEPTION 'Current worker should complete the event';
    END IF;
    IF finish_outbox_event(event_row.event_uuid, event_row.lease_uuid, true) THEN
        RAISE EXCEPTION 'A lease must not complete an event twice';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM outbox_event WHERE event_uuid = event_row.event_uuid AND status = 'SENT') THEN
        RAISE EXCEPTION 'Completion must be recorded once per lease';
    END IF;
    RAISE NOTICE 'PASS: outbox uniqueness, privacy, leases, retry, exhaustion and completion';
END;
$$;

ROLLBACK;
