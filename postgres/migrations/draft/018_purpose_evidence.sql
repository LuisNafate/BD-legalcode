BEGIN;

-- Una finalidad forma parte de la evidencia histórica en cuanto puede mostrarse a un titular:
-- el texto, el código, el tipo y el Aviso que la declara deben seguir siendo los que se vieron.
-- Por eso no se edita ni se elimina si ya tiene consentimientos o si su Aviso ya entró en vigor,
-- aunque todavía no tenga consentimientos: el formulario pudo haber cargado esas opciones y el
-- backend solo valida los UUID. Los cambios se publican como finalidades de una nueva versión del
-- Aviso, con UUID nuevos; unas opciones anteriores reciben entonces 422 PURPOSE_NOT_CURRENT.
-- Las finalidades de un Aviso que aún no entra en vigor se pueden corregir mientras no tengan
-- consentimientos.
--
-- Es un trigger AFTER para que NOT NULL, CHECK y las llaves foráneas (triggers RI_*,
-- que se ejecutan antes por orden de nombre) conserven sus propios códigos de error.
CREATE FUNCTION protect_processing_purpose_evidence() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM consent WHERE purpose_id = OLD.id)
       OR EXISTS (SELECT 1 FROM legal_document notice
                   WHERE notice.id = OLD.legal_document_id
                     AND notice.effective_from <= statement_timestamp()) THEN
        IF TG_OP = 'DELETE' OR to_jsonb(NEW) IS DISTINCT FROM to_jsonb(OLD) THEN
            RAISE EXCEPTION 'Processing purposes that are consented or in force require a new privacy notice version'
                USING ERRCODE = '23514';
        END IF;
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER processing_purpose_evidence AFTER UPDATE OR DELETE ON processing_purpose
FOR EACH ROW EXECUTE FUNCTION protect_processing_purpose_evidence();

-- Serializa el registro de consentimientos con las ediciones de su finalidad. La llave foránea
-- solo toma FOR KEY SHARE, que no choca con un UPDATE de columnas que no son llave, así que sin
-- este bloqueo un consentimiento sin confirmar no se ve desde el trigger anterior y la edición
-- concurrente se confirmaría. FOR SHARE sí choca con FOR NO KEY UPDATE y con FOR UPDATE:
--   * si el consentimiento va primero, la edición espera y luego la rechaza el trigger anterior;
--   * si la edición va primero, el consentimiento espera y se registra contra el texto confirmado.
CREATE FUNCTION lock_consented_processing_purpose() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM 1 FROM processing_purpose WHERE id = NEW.purpose_id FOR SHARE;
    RETURN NEW;
END;
$$;

CREATE TRIGGER consent_locks_processing_purpose BEFORE INSERT OR UPDATE OF purpose_id ON consent
FOR EACH ROW EXECUTE FUNCTION lock_consented_processing_purpose();

COMMIT;
