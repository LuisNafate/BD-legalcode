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
-- Backend exige exactamente un documento vigente por tipo; con dos vigentes a la vez, el
-- registro responde 503 (REGISTRATION_CONFIGURATION_INVALID). Por eso, antes de insertar, la
-- semilla compara los intervalos de vigencia [effective_from, effective_to) de cada tipo: los
-- documentos existentes y el suyo si todavía no existe. Si dos intervalos se superponen ahora o
-- en el futuro (también una versión que aún no entra en vigor), se detiene (23514) sin insertar
-- ni modificar nada y nombra los intervalos. Los intervalos contiguos, donde uno termina cuando
-- empieza el otro, se aceptan; las superposiciones que ya terminaron se ignoran. Para resolverlo,
-- ajusta effective_to de la versión anterior al inicio de la siguiente y repite.
-- Si estos mismos documentos ya están cargados y no hay superposiciones, no cambia nada.
BEGIN;

DO $$
DECLARE
    overlapping text;
BEGIN
    -- Las fechas de inicio deben coincidir con las de los INSERT de abajo.
    WITH seed(doc_type, version, effective_from) AS (VALUES
        ('PRIVACY_NOTICE', '1.2', timestamptz '2026-10-20 00:00:00-06'),
        ('TERMS', '1.0', timestamptz '2026-10-30 00:00:00-06')),
    intervals AS (
        SELECT d.doc_type, d.version, d.effective_from, d.effective_to, '' AS origin
          FROM legal_document d
         WHERE d.doc_type IN (SELECT doc_type FROM seed)
        UNION ALL
        SELECT s.doc_type, s.version, s.effective_from, NULL, ' (semilla)'
          FROM seed s
         WHERE NOT EXISTS (SELECT 1 FROM legal_document loaded
                            WHERE loaded.doc_type = s.doc_type AND loaded.version = s.version)
    ),
    labeled AS (
        SELECT *, format('%s %s [%s, %s)%s', doc_type, version, effective_from,
                         coalesce(effective_to::text, 'sin fin'), origin) AS label
          FROM intervals
    )
    SELECT string_agg(format('%s se superpone con %s', a.label, b.label), '; ' ORDER BY a.label, b.label)
      INTO overlapping
      FROM labeled a
      JOIN labeled b ON b.doc_type = a.doc_type AND a.version < b.version
     WHERE a.effective_from < coalesce(b.effective_to, 'infinity')
       AND b.effective_from < coalesce(a.effective_to, 'infinity')
       AND least(coalesce(a.effective_to, 'infinity'), coalesce(b.effective_to, 'infinity'))
           > statement_timestamp();
    IF overlapping IS NOT NULL THEN
        RAISE EXCEPTION 'Semilla de registro detenida: hay vigencias superpuestas del mismo tipo: %', overlapping
            USING ERRCODE = '23514',
                  HINT = 'Ajusta effective_to de la versión anterior al inicio de la siguiente (intervalos contiguos) y repite. Con dos documentos vigentes a la vez, el registro responde 503.';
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
