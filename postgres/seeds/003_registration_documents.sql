-- Documentos legales y finalidades del registro para DESARROLLO.
-- Idempotente: volver a ejecutarla no modifica ni duplica filas existentes.
--
-- Fuentes:
--   Aviso de Privacidad, versión 1.2, en vigor desde el 20 de octubre de 2026 (p. 1).
--     Finalidades: sección 3 (p. 2). URL del texto vigente: sección 12 y p. 5.
--   Términos y Condiciones de Uso, versión 1.0, vigente desde el 30 de octubre de 2026 (p. 1).
--
-- Pendientes que esta semilla NO resuelve:
--   * «Elaborar estadísticas agregadas y disociadas de uso» aparece como finalidad secundaria
--     en la p. 2 del Aviso, pero la p. 5 no le asigna casilla. No se carga hasta decidir si
--     requiere consentimiento (OPTIONAL) o queda fuera por tratarse de datos disociados.
--   * Los Términos no publican URL; la de abajo es un marcador de desarrollo.
--   * sha256 es el de las copias PDF entregadas. La firma impresa en la p. 5 del Aviso
--     («7f8a3c...d9e1») está truncada y no coincide con el PDF; falta el hash oficial.
--   * La p. 5 redacta las casillas opcionales de forma distinta a la p. 2 («encuestas didácticas
--     de mejora» frente a «de satisfacción»); description conserva el texto de la p. 2.
--
-- Backend exige exactamente un documento vigente por tipo; con dos vigentes, el registro
-- responde 503 (REGISTRATION_CONFIGURATION_INVALID). Por eso, antes de insertar, la semilla
-- cuenta para cada tipo los documentos que quedarían vigentes: los que ya lo están y el suyo
-- si todavía no existe. Si serían más de uno, se detiene (23514) sin insertar ni modificar
-- nada y los nombra. Ocurre tanto si otra versión ya estaba vigente antes de cargarla como si
-- apareció después de cargarla. Cierra la versión que sobra con effective_to y repite.
-- Si estos mismos documentos ya están cargados y nada más está vigente, no cambia nada.
BEGIN;

DO $$
DECLARE
    conflicting text;
BEGIN
    WITH seed(doc_type, version) AS (VALUES ('PRIVACY_NOTICE', '1.2'), ('TERMS', '1.0')),
    would_be_current AS (
        SELECT d.doc_type, format('%s %s (vigente desde %s)', d.doc_type, d.version, d.effective_from) AS label
          FROM legal_document d JOIN seed USING (doc_type)
         WHERE d.effective_from <= statement_timestamp()
           AND (d.effective_to IS NULL OR d.effective_to > statement_timestamp())
        UNION ALL
        SELECT seed.doc_type, format('%s %s (semilla)', seed.doc_type, seed.version)
          FROM seed
         WHERE NOT EXISTS (SELECT 1 FROM legal_document loaded
                            WHERE loaded.doc_type = seed.doc_type AND loaded.version = seed.version)
    )
    SELECT string_agg(label, '; ' ORDER BY label)
      INTO conflicting
      FROM would_be_current
     WHERE doc_type IN (SELECT doc_type FROM would_be_current GROUP BY doc_type HAVING count(*) > 1);
    IF conflicting IS NOT NULL THEN
        RAISE EXCEPTION 'Semilla de registro detenida: habría documentos vigentes distintos del mismo tipo: %', conflicting
            USING ERRCODE = '23514',
                  HINT = 'Cierra la versión que sobra con effective_to y repite. Con dos documentos vigentes del mismo tipo, el registro responde 503.';
    END IF;
END;
$$;

INSERT INTO legal_document (public_uuid, doc_type, version, url, sha256, effective_from) VALUES
    ('50000000-0000-4000-8000-000000000001', 'PRIVACY_NOTICE', '1.2',
     'https://legalcode.upchiapas.edu.mx/privacidad',
     'b2b8e198b0741a724e5cec332cc059505475461777f8dbd907bfee0d4fa44d8e',
     '2026-10-20 00:00:00-06'),
    ('50000000-0000-4000-8000-000000000002', 'TERMS', '1.0',
     'https://example.test/legalcode/terminos/1.0',
     'f9b98d522988221afb69950c0fcd9d9b17f8a3c2bb6b03bbbe7849be66503a01',
     '2026-10-30 00:00:00-06')
ON CONFLICT (doc_type, version) DO NOTHING;

INSERT INTO processing_purpose (public_uuid, legal_document_id, code, description, purpose_type)
SELECT p.public_uuid::uuid, d.id, p.code, p.description, p.purpose_type
FROM legal_document d
CROSS JOIN (VALUES
    -- Finalidades primarias (necesarias para el servicio).
    ('50000000-0000-4000-8000-000000000101', 'ACCOUNT',
     'Crear, autenticar y salvaguardar tu cuenta de usuario.', 'REQUIRED'),
    ('50000000-0000-4000-8000-000000000102', 'PLATFORM_ACCESS',
     'Brindarte acceso al simulador, auditor normativo y Lex.', 'REQUIRED'),
    ('50000000-0000-4000-8000-000000000103', 'TEACHER_EVALUATION',
     'Poner calificaciones y avances a disposición de tu docente titular para la evaluación del curso escolar.', 'REQUIRED'),
    ('50000000-0000-4000-8000-000000000104', 'COMPLIANCE_REPORTS',
     'Generar tus Reportes de Cumplimiento Normativo (RCN).', 'REQUIRED'),
    ('50000000-0000-4000-8000-000000000105', 'ARCO_REQUESTS',
     'Atender solicitudes de derechos ARCO y revocación.', 'REQUIRED'),
    -- Finalidades secundarias con casilla en la p. 5.
    ('50000000-0000-4000-8000-000000000201', 'SURVEYS',
     'Invitarte por correo a encuestas didácticas de satisfacción.', 'OPTIONAL'),
    ('50000000-0000-4000-8000-000000000202', 'GROUP_BADGES',
     'Mostrar tus insignias y logros al tablero de tu grupo.', 'OPTIONAL')
) AS p(public_uuid, code, description, purpose_type)
WHERE d.doc_type = 'PRIVACY_NOTICE' AND d.version = '1.2'
ON CONFLICT (legal_document_id, code) DO NOTHING;

COMMIT;
