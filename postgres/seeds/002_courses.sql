BEGIN;
INSERT INTO course(public_uuid,code,title,description) VALUES
('d782ee34-08b7-46d8-840b-73adee875001','LFDA','Derecho de autor y software','Ruta de aprendizaje sobre autoría y licencias.'),
('d782ee34-08b7-46d8-840b-73adee875002','LFPDPPP','Privacidad y datos personales','Ruta de aprendizaje sobre protección de datos personales.'),
('d782ee34-08b7-46d8-840b-73adee875003','LFEA','Firma electrónica avanzada','Ruta de aprendizaje sobre identidad y firma electrónica.')
ON CONFLICT(code) DO NOTHING;
COMMIT;
