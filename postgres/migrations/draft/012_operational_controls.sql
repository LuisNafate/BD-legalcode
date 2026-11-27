BEGIN;

CREATE FUNCTION guard_consent_history() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP='DELETE' OR NEW.user_id<>OLD.user_id OR NEW.purpose_id<>OLD.purpose_id
        OR NEW.granted_at<>OLD.granted_at OR NEW.channel<>OLD.channel
        OR OLD.revoked_at IS NOT NULL OR NEW.revoked_at IS NULL THEN
        RAISE EXCEPTION 'Consent evidence can only be revoked once' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER consent_history BEFORE UPDATE OR DELETE ON consent FOR EACH ROW EXECUTE FUNCTION guard_consent_history();

CREATE FUNCTION protect_legal_document_evidence() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM document_acceptance WHERE legal_document_id=OLD.id)
        OR EXISTS (SELECT 1 FROM consent c JOIN processing_purpose p ON p.id=c.purpose_id
                   WHERE p.legal_document_id=OLD.id) THEN
        IF TG_OP='DELETE' OR (to_jsonb(NEW)-'effective_to') IS DISTINCT FROM (to_jsonb(OLD)-'effective_to') THEN
            RAISE EXCEPTION 'Accepted legal documents require a new version' USING ERRCODE='23514';
        END IF;
    END IF;
    RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$$;
CREATE TRIGGER legal_document_evidence BEFORE UPDATE OR DELETE ON legal_document
FOR EACH ROW EXECUTE FUNCTION protect_legal_document_evidence();

CREATE FUNCTION check_suppression_ledger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM privacy_request p JOIN user_account u ON u.id=p.user_id
        WHERE p.id=NEW.request_id AND u.public_uuid=NEW.user_public_uuid AND p.request_type='CANCEL'
          AND p.deletion_scheduled_at IS NOT NULL AND NEW.suppressed_at>=p.deletion_scheduled_at
          AND statement_timestamp()>=p.deletion_scheduled_at AND u.status='ANONYMIZED') THEN
        RAISE EXCEPTION 'Suppression ledger requires an expired cancellation for this account' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER suppression_ledger_origin BEFORE INSERT ON suppression_ledger FOR EACH ROW EXECUTE FUNCTION check_suppression_ledger();

CREATE FUNCTION protect_privacy_schedule() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.extended AND NOT NEW.extended THEN
        RAISE EXCEPTION 'ARCO extension cannot be revoked and reused' USING ERRCODE='23514';
    END IF;
    IF NEW.received_at<>OLD.received_at OR NEW.user_id<>OLD.user_id OR NEW.request_type<>OLD.request_type THEN
        RAISE EXCEPTION 'ARCO origin is immutable' USING ERRCODE='23514';
    END IF;
    IF NEW.extended IS DISTINCT FROM OLD.extended THEN
        NEW.due_response_at := add_working_days(OLD.due_response_at,20);
    ELSIF NEW.due_response_at<>OLD.due_response_at THEN
        RAISE EXCEPTION 'Change deadline through a single extension' USING ERRCODE='23514';
    END IF;
    IF NEW.responded_at IS NOT NULL AND OLD.responded_at IS NULL THEN
        NEW.due_effective_at := add_working_days((NEW.responded_at AT TIME ZONE 'America/Mexico_City')::date,15);
    END IF;
    IF OLD.status='COMPLETED' THEN
        RAISE EXCEPTION 'Completed ARCO request is immutable' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER privacy_schedule BEFORE UPDATE ON privacy_request FOR EACH ROW EXECUTE FUNCTION protect_privacy_schedule();

CREATE FUNCTION reject_delete() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'Historical evidence cannot be deleted' USING ERRCODE='23514';
END;
$$;
CREATE TRIGGER certificate_no_delete BEFORE DELETE ON certificate FOR EACH ROW EXECUTE FUNCTION reject_delete();
CREATE TRIGGER audit_no_delete BEFORE DELETE ON audit_run FOR EACH ROW EXECUTE FUNCTION reject_delete();
CREATE TRIGGER privacy_no_delete BEFORE DELETE ON privacy_request FOR EACH ROW EXECUTE FUNCTION reject_delete();

CREATE INDEX generated_document_owner_idx ON generated_document(owner_user_id);
CREATE INDEX project_owner_idx ON software_project(owner_user_id,status);
CREATE INDEX attempt_item_revision_idx ON attempt_item(revision_uuid);
CREATE INDEX audit_template_revision_idx ON audit_run(template_revision_uuid);

ALTER TABLE document_revision_registry ADD COLUMN import_batch_id bigint REFERENCES import_batch(id);
ALTER TABLE legal_source ADD COLUMN import_batch_id bigint REFERENCES import_batch(id);

CREATE FUNCTION validate_import_publication() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    batch_id_value bigint;
BEGIN
    SELECT import_batch_id INTO batch_id_value
    FROM document_revision_registry WHERE revision_uuid=NEW.revision_uuid AND status='PUBLISHED';
    IF batch_id_value IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM import_batch WHERE id=batch_id_value AND status='APPLIED'
    ) THEN
        RAISE EXCEPTION 'Imported content requires an applied batch' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER import_publication AFTER INSERT OR UPDATE ON document_revision_registry
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION validate_import_publication();

CREATE FUNCTION validate_imported_row() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.status='PUBLISHED' AND NEW.import_batch_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM import_batch WHERE id=NEW.import_batch_id AND status='APPLIED'
    ) THEN
        RAISE EXCEPTION 'Imported publication requires an applied batch' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER source_import_publication AFTER INSERT OR UPDATE ON legal_source
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION validate_imported_row();
CREATE CONSTRAINT TRIGGER lex_import_publication AFTER INSERT OR UPDATE ON lex_dialog_node
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION validate_imported_row();

CREATE FUNCTION protect_import_batch() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.status<>'VALIDATING' THEN
        RAISE EXCEPTION 'Finalized import batch is immutable' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER import_batch_final BEFORE UPDATE ON import_batch FOR EACH ROW EXECUTE FUNCTION protect_import_batch();

CREATE FUNCTION schedule_cancellation(request_id_value bigint) RETURNS timestamptz LANGUAGE plpgsql AS $$
DECLARE
    request privacy_request%ROWTYPE;
    schedule timestamptz := statement_timestamp() + interval '30 days';
BEGIN
    SELECT * INTO STRICT request FROM privacy_request WHERE id=request_id_value FOR UPDATE;
    IF request.request_type<>'CANCEL' OR request.status NOT IN ('RESPONDED','BLOCKED') THEN
        RAISE EXCEPTION 'A verified and responded cancellation is required' USING ERRCODE='23514';
    END IF;
    IF request.deletion_scheduled_at IS NOT NULL THEN
        RETURN request.deletion_scheduled_at;
    END IF;
    UPDATE user_account SET status='PENDING_DELETION',deletion_scheduled_at=schedule WHERE id=request.user_id;
    UPDATE privacy_request SET status='BLOCKED',deletion_scheduled_at=schedule WHERE id=request_id_value;
    RETURN schedule;
END;
$$;

CREATE VIEW reconciliation_registry AS
SELECT revision_uuid,entity_uuid,entity_type,revision_no,schema_version,mongo_collection,
       mongo_document_id,checksum,status
FROM document_revision_registry WHERE status IN ('PUBLISHED','ARCHIVED');

CREATE VIEW certificate_verification AS
SELECT id,folio,status,course_title,version_no,issued_at,
       CASE WHEN status='VALID' THEN 'APPROVED' ELSE status END AS result
FROM certificate;

CREATE VIEW learning_metrics AS
SELECT course_version_id,kind,status,count(*) AS attempts,
       round(avg(score),2) AS mean_score
FROM learning_attempt GROUP BY course_version_id,kind,status;

COMMIT;
