BEGIN;
INSERT INTO legal_code(code,name,kind,color_token,official_url) VALUES
('LFDA','Ley Federal del Derecho de Autor','LAW','#F0418A','https://www.diputados.gob.mx/LeyesBiblio/'),
('LFPDPPP','Ley Federal de Protección de Datos Personales en Posesión de los Particulares','LAW','#1E9BFF','https://www.diputados.gob.mx/LeyesBiblio/'),
('LFEA','Ley de Firma Electrónica Avanzada','LAW','#B5DC10','https://www.diputados.gob.mx/LeyesBiblio/'),
('CCOM','Código de Comercio','CODE','#FFC21A','https://www.diputados.gob.mx/LeyesBiblio/'),
('CPF','Código Penal Federal','CODE','#FF5C39','https://www.diputados.gob.mx/LeyesBiblio/'),
('CCF','Código Civil Federal','CODE','#14B865','https://www.diputados.gob.mx/LeyesBiblio/'),
('ACM_IEEE','Ética profesional de ingeniería de software','ETHICS_STANDARD','#0D1511','https://www.acm.org/code-of-ethics')
ON CONFLICT(code) DO NOTHING;

INSERT INTO achievement(code,name,description,criteria_type,criteria_value,icon_name,alt_text) VALUES
('FIRST_LEVEL','Primeros pasos','Completar un nivel','LEVELS_COMPLETED',1,'footprints','Primer nivel completado'),
('PERFECT_LEVEL','Excelencia normativa','Obtener cinco estrellas','PERFECT_LEVEL',1,'star','Nivel perfecto'),
('FIRST_MASTERY','Maestro legal','Aprobar una maestría','COURSE_MASTERED',1,'award','Curso acreditado'),
('FIRST_AUDIT','Proyecto auditado','Completar una auditoría','FIRST_AUDIT',1,'clipboard-check','Primera auditoría')
ON CONFLICT(code) DO NOTHING;

INSERT INTO audit_trait(code,description)
SELECT code,description FROM (VALUES
('PERSONAL_DATA','Datos personales'),('SENSITIVE_DATA','Datos sensibles'),
('THIRD_PARTIES','Terceros'),('COPYLEFT','Dependencias copyleft'),
('E_SIGNATURE','Firma electrónica'),('COMMERCE','Comercio'),
('ACCESS_CONTROL','Control de acceso'),('EXTERNAL_USERS','Usuarios externos'),
('CLIENT','Cliente'),('THIRD_PARTY_DATA','Datos de terceros'),
('PROCESSORS','Remisión a proveedores'),('CONTROL_EVASION','Evasión de controles')
) AS t(code,description) ON CONFLICT(code) DO NOTHING;
COMMIT;
