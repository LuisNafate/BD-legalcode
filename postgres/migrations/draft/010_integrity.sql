BEGIN;

CREATE FUNCTION touch_updated_at() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.updated_at := statement_timestamp();
    RETURN NEW;
END;
$$;
CREATE TRIGGER user_touch BEFORE UPDATE ON user_account FOR EACH ROW EXECUTE FUNCTION touch_updated_at();
CREATE TRIGGER course_touch BEFORE UPDATE ON course FOR EACH ROW EXECUTE FUNCTION touch_updated_at();
CREATE TRIGGER project_touch BEFORE UPDATE ON software_project FOR EACH ROW EXECUTE FUNCTION touch_updated_at();

CREATE FUNCTION protect_revision() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.status IN ('PUBLISHED','ARCHIVED') THEN
        IF TG_OP = 'DELETE' OR (to_jsonb(NEW)-'status') IS DISTINCT FROM (to_jsonb(OLD)-'status')
            OR NEW.status NOT IN ('PUBLISHED','ARCHIVED') OR (OLD.status='ARCHIVED' AND NEW.status<>'ARCHIVED') THEN
            RAISE EXCEPTION 'Published revision is immutable' USING ERRCODE='23514';
        END IF;
    END IF;
    RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$$;
CREATE TRIGGER registry_immutable BEFORE UPDATE OR DELETE ON document_revision_registry
FOR EACH ROW EXECUTE FUNCTION protect_revision();

CREATE FUNCTION protect_legal_source() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.status <> 'DRAFT' AND (
        TG_OP='DELETE' OR (to_jsonb(NEW)-'status') IS DISTINCT FROM (to_jsonb(OLD)-'status')
        OR NEW.status <> 'SUPERSEDED'
    ) THEN
        RAISE EXCEPTION 'Published legal source is immutable; create a new revision' USING ERRCODE='23514';
    END IF;
    RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$$;
CREATE TRIGGER legal_source_immutable BEFORE UPDATE OR DELETE ON legal_source
FOR EACH ROW EXECUTE FUNCTION protect_legal_source();

CREATE FUNCTION check_revision_basis() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    revision_id uuid;
    registry document_revision_registry%ROWTYPE;
BEGIN
    IF TG_TABLE_NAME='document_revision_registry' THEN
        revision_id := NEW.revision_uuid;
    ELSE
        revision_id := coalesce(NEW.revision_uuid,OLD.revision_uuid);
    END IF;
    SELECT * INTO registry FROM document_revision_registry WHERE revision_uuid=revision_id;
    IF registry.status='PUBLISHED' AND registry.entity_type IN ('EXERCISE','GLOSSARY','AUDIT_TEMPLATE')
        AND NOT EXISTS (
            SELECT 1 FROM revision_legal_basis b JOIN legal_source s ON s.id=b.legal_source_id
            WHERE b.revision_uuid=revision_id AND s.status='PUBLISHED'
        ) THEN
        RAISE EXCEPTION 'RN-02: publication requires a published legal source' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER revision_basis_required AFTER INSERT OR UPDATE ON document_revision_registry
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_revision_basis();
CREATE CONSTRAINT TRIGGER revision_basis_changed AFTER INSERT OR UPDATE OR DELETE ON revision_legal_basis
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_revision_basis();

CREATE FUNCTION protect_basis() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    -- Serialize with the publication transaction.
    PERFORM 1 FROM document_revision_registry
        WHERE revision_uuid=coalesce(NEW.revision_uuid,OLD.revision_uuid) FOR UPDATE;
    IF TG_OP<>'INSERT' AND EXISTS (
        SELECT 1 FROM document_revision_registry
        WHERE revision_uuid=OLD.revision_uuid AND status IN ('PUBLISHED','ARCHIVED')
    ) THEN
        RAISE EXCEPTION 'Published legal basis cannot change' USING ERRCODE='23514';
    END IF;
    IF TG_OP='INSERT' AND EXISTS (
        SELECT 1 FROM document_revision_registry
        WHERE revision_uuid=NEW.revision_uuid AND status IN ('PUBLISHED','ARCHIVED')
    ) THEN
        RAISE EXCEPTION 'Add legal basis before publishing a revision' USING ERRCODE='23514';
    END IF;
    RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$$;
CREATE TRIGGER basis_immutable BEFORE INSERT OR UPDATE OR DELETE ON revision_legal_basis
FOR EACH ROW EXECUTE FUNCTION protect_basis();

CREATE FUNCTION validate_course_publication(version_id bigint) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    version course_version%ROWTYPE;
    level_count integer;
BEGIN
    SELECT * INTO version FROM course_version WHERE id=version_id FOR UPDATE;
    IF version.status<>'PUBLISHED' THEN RETURN; END IF;
    SELECT count(*) INTO level_count FROM level WHERE course_version_id=version_id;
    IF level_count=0 OR EXISTS (
        SELECT 1 FROM level l WHERE l.course_version_id=version_id AND
        (l.status<>'PUBLISHED' OR (SELECT count(*) FROM level_item_ref WHERE level_id=l.id)<>10)
    ) OR (SELECT max(position) FROM level WHERE course_version_id=version_id)<>level_count THEN
        RAISE EXCEPTION 'Publication requires consecutive published levels with ten items each' USING ERRCODE='23514';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM document_revision_registry
        WHERE revision_uuid=version.publication_uuid AND entity_type='COURSE_PUBLICATION'
          AND entity_uuid=(SELECT public_uuid FROM course WHERE id=version.course_id)
          AND revision_no=version.version_no AND checksum=version.checksum AND status='PUBLISHED'
    ) THEN
        RAISE EXCEPTION 'Invalid course publication registry/checksum' USING ERRCODE='23514';
    END IF;
    IF EXISTS (
        SELECT 1 FROM level_item_ref i JOIN level l ON l.id=i.level_id
        JOIN document_revision_registry r ON r.revision_uuid=i.revision_uuid
        WHERE l.course_version_id=version_id AND (r.entity_type<>'EXERCISE' OR r.status<>'PUBLISHED')
    ) OR EXISTS (
        SELECT 1 FROM mastery_pool_item i JOIN document_revision_registry r ON r.revision_uuid=i.revision_uuid
        WHERE i.course_version_id=version_id AND (r.entity_type<>'EXERCISE' OR r.status<>'PUBLISHED')
    ) THEN
        RAISE EXCEPTION 'Publication contains an invalid exercise revision' USING ERRCODE='23514';
    END IF;
    IF (SELECT count(*) FROM mastery_pool_item WHERE course_version_id=version_id)<version.mastery_pool_min
        OR (SELECT count(*) FROM mastery_pool_item p WHERE p.course_version_id=version_id AND NOT EXISTS (
            SELECT 1 FROM level_item_ref i JOIN level l ON l.id=i.level_id
            WHERE l.course_version_id=version_id AND i.revision_uuid=p.revision_uuid
        ))<version.mastery_size OR EXISTS (
            SELECT 1 FROM mastery_pool_item p WHERE p.course_version_id=version_id AND p.from_level IS DISTINCT FROM EXISTS (
                SELECT 1 FROM level_item_ref i JOIN level l ON l.id=i.level_id
                WHERE l.course_version_id=version_id AND i.revision_uuid=p.revision_uuid
            )
        ) THEN
        RAISE EXCEPTION 'Mastery pool requires at least forty items, twenty outside levels, and correct membership' USING ERRCODE='23514';
    END IF;
END;
$$;

CREATE FUNCTION check_course_publication() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM validate_course_publication(NEW.id);
    RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER course_publication_valid AFTER INSERT OR UPDATE ON course_version
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_course_publication();

CREATE FUNCTION protect_course_structure() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    version_id bigint;
BEGIN
    IF TG_TABLE_NAME='level_item_ref' THEN
        SELECT course_version_id INTO version_id FROM level WHERE id=coalesce(NEW.level_id,OLD.level_id);
    ELSE
        version_id := coalesce(NEW.course_version_id,OLD.course_version_id);
    END IF;
    PERFORM 1 FROM course_version WHERE id=version_id FOR UPDATE;
    IF EXISTS (SELECT 1 FROM course_version WHERE id=version_id AND status<>'DRAFT') THEN
        RAISE EXCEPTION 'Published course structure is immutable' USING ERRCODE='23514';
    END IF;
    IF TG_OP='UPDATE' THEN
        IF TG_TABLE_NAME='level_item_ref' THEN
            IF NEW.level_id<>OLD.level_id THEN
                RAISE EXCEPTION 'Move an item with delete/insert in draft' USING ERRCODE='23514';
            END IF;
        ELSE
            IF NEW.course_version_id<>OLD.course_version_id THEN
                RAISE EXCEPTION 'Cannot move a course component' USING ERRCODE='23514';
            END IF;
        END IF;
    END IF;
    RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$$;
CREATE TRIGGER level_structure BEFORE INSERT OR UPDATE OR DELETE ON level FOR EACH ROW EXECUTE FUNCTION protect_course_structure();
CREATE TRIGGER item_structure BEFORE INSERT OR UPDATE OR DELETE ON level_item_ref FOR EACH ROW EXECUTE FUNCTION protect_course_structure();
CREATE TRIGGER pool_structure BEFORE INSERT OR UPDATE OR DELETE ON mastery_pool_item FOR EACH ROW EXECUTE FUNCTION protect_course_structure();

CREATE FUNCTION protect_course_version() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.status<>'DRAFT' AND (TG_OP='DELETE'
        OR (to_jsonb(NEW)-'status') IS DISTINCT FROM (to_jsonb(OLD)-'status')
        OR NEW.status <> 'RETIRED') THEN
        RAISE EXCEPTION 'Published version is immutable; create a new version' USING ERRCODE='23514';
    END IF;
    RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$$;
CREATE TRIGGER course_version_immutable BEFORE UPDATE OR DELETE ON course_version
FOR EACH ROW EXECUTE FUNCTION protect_course_version();

CREATE FUNCTION protect_attempt_history() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.status<>'IN_PROGRESS' THEN
        RAISE EXCEPTION 'Closed attempts are immutable' USING ERRCODE='23514';
    END IF;
    IF TG_OP='UPDATE' AND (NEW.user_id,NEW.course_version_id,NEW.level_id,NEW.kind,NEW.item_count,NEW.public_uuid)
        IS DISTINCT FROM (OLD.user_id,OLD.course_version_id,OLD.level_id,OLD.kind,OLD.item_count,OLD.public_uuid) THEN
        RAISE EXCEPTION 'Attempt context is immutable' USING ERRCODE='23514';
    END IF;
    RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$$;
CREATE TRIGGER attempt_history BEFORE UPDATE OR DELETE ON learning_attempt FOR EACH ROW EXECUTE FUNCTION protect_attempt_history();

CREATE FUNCTION protect_attempt_item() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    attempt learning_attempt%ROWTYPE;
BEGIN
    IF TG_OP<>'INSERT' THEN
        RAISE EXCEPTION 'Frozen attempt items are immutable' USING ERRCODE='23514';
    END IF;
    SELECT * INTO STRICT attempt FROM learning_attempt WHERE id=NEW.attempt_id FOR UPDATE;
    IF attempt.status<>'IN_PROGRESS' OR NEW.sequence_no>attempt.item_count OR NOT EXISTS (
        SELECT 1 FROM document_revision_registry WHERE revision_uuid=NEW.revision_uuid
            AND entity_type='EXERCISE' AND status='PUBLISHED'
    ) THEN
        RAISE EXCEPTION 'Invalid attempt item' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER attempt_item_frozen BEFORE INSERT OR UPDATE OR DELETE ON attempt_item FOR EACH ROW EXECUTE FUNCTION protect_attempt_item();

CREATE FUNCTION protect_evidence() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'Evidence rows are append-only' USING ERRCODE='23514';
END;
$$;
CREATE TRIGGER answer_immutable BEFORE UPDATE OR DELETE ON attempt_answer FOR EACH ROW EXECUTE FUNCTION protect_evidence();
CREATE TRIGGER acceptance_immutable BEFORE UPDATE OR DELETE ON document_acceptance FOR EACH ROW EXECUTE FUNCTION protect_evidence();
CREATE TRIGGER ledger_immutable BEFORE UPDATE OR DELETE ON suppression_ledger FOR EACH ROW EXECUTE FUNCTION protect_evidence();

CREATE FUNCTION protect_progress() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    attempt learning_attempt%ROWTYPE;
    version course_version%ROWTYPE;
BEGIN
    IF TG_TABLE_NAME='level_progress' THEN
        SELECT * INTO attempt FROM learning_attempt WHERE id=NEW.best_attempt_id;
        IF attempt.status<>'PASSED' OR attempt.kind<>'LEVEL' OR attempt.user_id<>NEW.user_id
            OR attempt.level_id<>NEW.level_id OR attempt.score<>NEW.best_score OR attempt.stars<>NEW.best_stars THEN
            RAISE EXCEPTION 'Progress requires its own passed attempt' USING ERRCODE='23514';
        END IF;
        IF TG_OP='UPDATE' AND (NEW.best_stars<OLD.best_stars OR NEW.best_score<OLD.best_score
            OR NEW.first_score<>OLD.first_score OR NEW.attempts_count<OLD.attempts_count) THEN
            RAISE EXCEPTION 'Progress cannot decrease or rewrite first score' USING ERRCODE='23514';
        END IF;
    ELSE
        SELECT * INTO STRICT version FROM course_version WHERE id=NEW.course_version_id;
        IF NEW.course_score IS DISTINCT FROM round(
            (version.activities_weight*NEW.activities_score+version.exam_weight*NEW.best_mastery_score)/100,2) THEN
            RAISE EXCEPTION 'Course grade differs from version weights' USING ERRCODE='23514';
        END IF;
        IF TG_OP='UPDATE' AND OLD.best_mastery_score IS NOT NULL
            AND (NEW.best_mastery_score IS NULL OR NEW.best_mastery_score<OLD.best_mastery_score) THEN
            RAISE EXCEPTION 'Best mastery score cannot decrease' USING ERRCODE='23514';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER level_progress_integrity BEFORE INSERT OR UPDATE ON level_progress FOR EACH ROW EXECUTE FUNCTION protect_progress();
CREATE TRIGGER course_progress_integrity BEFORE INSERT OR UPDATE ON course_progress FOR EACH ROW EXECUTE FUNCTION protect_progress();

CREATE FUNCTION check_certificate() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP='UPDATE' AND ((to_jsonb(NEW)-'status'-'holder_name'-'course_title'-'version_no'-'generated_document_id')
        IS DISTINCT FROM (to_jsonb(OLD)-'status'-'holder_name'-'course_title'-'version_no'-'generated_document_id')
        OR (NEW.status<>'UNAVAILABLE' AND (NEW.holder_name,NEW.course_title,NEW.version_no)
            IS DISTINCT FROM (OLD.holder_name,OLD.course_title,OLD.version_no))
        OR OLD.status='UNAVAILABLE' OR (OLD.status='REPLACED' AND NEW.status='VALID')) THEN
        RAISE EXCEPTION 'Reissue a certificate to rectify its content' USING ERRCODE='23514';
    END IF;
    IF TG_OP='INSERT' AND NOT EXISTS (
        SELECT 1 FROM learning_attempt a JOIN course_progress p ON p.user_id=a.user_id AND p.course_version_id=a.course_version_id
        JOIN course_version v ON v.id=a.course_version_id
        WHERE a.id=NEW.mastery_attempt_id AND a.status='PASSED' AND a.kind='MASTERY'
          AND p.mastery_status='PASSED' AND p.course_score=NEW.score AND v.version_no=NEW.version_no
    ) THEN
        RAISE EXCEPTION 'Certificate requires an accredited version and matching grade' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER certificate_integrity BEFORE INSERT OR UPDATE ON certificate FOR EACH ROW EXECUTE FUNCTION check_certificate();

CREATE FUNCTION check_audit_revision() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP='UPDATE' AND OLD.status='COMPLETED' THEN
        RAISE EXCEPTION 'Completed audit is immutable' USING ERRCODE='23514';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM document_revision_registry WHERE revision_uuid=NEW.template_revision_uuid
        AND entity_type='AUDIT_TEMPLATE' AND status IN ('PUBLISHED','ARCHIVED')) THEN
        RAISE EXCEPTION 'Audit requires a published template revision' USING ERRCODE='23514';
    END IF;
    IF NEW.status='COMPLETED' AND NOT EXISTS (
        SELECT 1 FROM document_revision_registry WHERE revision_uuid=NEW.snapshot_revision_uuid
            AND entity_type='AUDIT_SNAPSHOT' AND entity_uuid=NEW.public_uuid
            AND status='PUBLISHED' AND checksum=NEW.snapshot_checksum
    ) THEN
        RAISE EXCEPTION 'Completed audit requires matching snapshot checksum' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER audit_revision_integrity BEFORE INSERT OR UPDATE ON audit_run FOR EACH ROW EXECUTE FUNCTION check_audit_revision();

COMMIT;
