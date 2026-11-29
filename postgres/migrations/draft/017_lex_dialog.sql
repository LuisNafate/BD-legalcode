BEGIN;

ALTER TABLE lex_dialog_node ADD COLUMN public_uuid uuid NOT NULL DEFAULT gen_random_uuid();
ALTER TABLE lex_dialog_node ADD CONSTRAINT lex_dialog_node_public_uuid_key UNIQUE (public_uuid);

INSERT INTO lex_expression (code, image_storage_key, alt_text)
VALUES ('GREETING', 'brand/lex-transparent.png', 'Lex, guía de LegalCode'),
       ('THINKING', 'brand/lex-transparent.png', 'Lex te invita a reflexionar')
ON CONFLICT (code) DO NOTHING;

INSERT INTO lex_dialog_node (node_key, context, message, expression_id, is_root, status)
SELECT 'legalcode.help.' || lower(content.context) || CASE WHEN content.is_root THEN '.root' ELSE '.tip' END,
       content.context, content.message, expression.id, content.is_root, 'PUBLISHED'
FROM (VALUES
    ('GLOBAL', true, 'Empieza por un curso y consulta sus conceptos antes de practicar.'),
    ('GLOBAL', false, 'La ruta muestra qué actividades están disponibles y en cuáles puedes mejorar.'),
    ('LEVEL', true, 'Lee el caso antes de elegir una respuesta.'),
    ('LEVEL', false, 'Identifica qué decisión pide el caso. Después de comprobar, revisa la explicación y su referencia.'),
    ('MASTERY', true, 'En el examen final aplicarás lo practicado en los niveles del curso.'),
    ('MASTERY', false, 'Si una opción parece plausible, compárala con lo que el caso realmente pregunta.'),
    ('AUDITOR', true, 'Responde sobre lo que el proyecto hace hoy.'),
    ('AUDITOR', false, 'Usa evidencia del proyecto al responder. El reporte reúne los hallazgos para revisarlos después.'),
    ('GLOSSARY', true, 'Busca un concepto por nombre o por palabras de su definición.'),
    ('GLOSSARY', false, 'Usa la referencia que aparece bajo cada definición para ubicar su fundamento.')
) AS content(context, is_root, message)
JOIN lex_expression AS expression ON expression.code = CASE WHEN content.is_root THEN 'GREETING' ELSE 'THINKING' END
WHERE NOT EXISTS (
    SELECT 1 FROM lex_dialog_node AS existing
    WHERE existing.context = content.context AND existing.is_root AND existing.status = 'PUBLISHED'
)
ON CONFLICT DO NOTHING;

INSERT INTO lex_dialog_option (node_id, position, label, target_node_id)
SELECT root.id, 1, 'Ver una sugerencia', tip.id
FROM lex_dialog_node AS root
JOIN lex_dialog_node AS tip ON tip.node_key = 'legalcode.help.' || lower(root.context) || '.tip'
WHERE root.node_key = 'legalcode.help.' || lower(root.context) || '.root'
  AND root.status = 'PUBLISHED' AND tip.status = 'PUBLISHED'
ON CONFLICT DO NOTHING;

COMMIT;
