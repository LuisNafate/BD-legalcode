BEGIN;

-- Una finalidad con consentimientos forma parte de la evidencia histórica: el texto,
-- el código, el tipo y el Aviso que la declara deben seguir siendo los que vio el titular.
-- Los cambios se publican como una finalidad de una nueva versión del Aviso.
--
-- Es un trigger AFTER para que NOT NULL, CHECK y las llaves foráneas (triggers RI_*,
-- que se ejecutan antes por orden de nombre) conserven sus propios códigos de error.
CREATE FUNCTION protect_processing_purpose_evidence() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM consent WHERE purpose_id = OLD.id) THEN
        IF TG_OP = 'DELETE' OR to_jsonb(NEW) IS DISTINCT FROM to_jsonb(OLD) THEN
            RAISE EXCEPTION 'Consented processing purposes require a new privacy notice version'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER processing_purpose_evidence AFTER UPDATE OR DELETE ON processing_purpose
FOR EACH ROW EXECUTE FUNCTION protect_processing_purpose_evidence();

COMMIT;
