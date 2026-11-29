# Migraciones PostgreSQL

Destino de migraciones versionadas para PostgreSQL 17. Deben ser reversibles cuando la operación lo permita y acompañarse de pruebas de restricciones.

Los archivos 001–012 de `draft/` implementan el modelo completo y conservan la ruta usada al iniciar el proyecto. Aplícalos con `tools/migrate.py` desde la raíz de BD. El migrador registra el hash de cada archivo y serializa las aplicaciones concurrentes. En una base existente que aplicó manualmente scripts iniciales, compara primero el esquema y registra una adopción revisada del historial. Consulta [integración](../../docs/integration.md).

`013_email_verification.sql` agrega la marca de primera verificación del correo.
El backend la consulta para que un enlace anterior no reactive una cuenta
deshabilitada.

`014_certificate_folio.sql` inicializa la secuencia de folios a partir de
las constancias existentes.

`015_audit_folio.sql` hace lo mismo para los reportes del auditor.

`016_privacy_intake.sql` agrega el detalle y organiza los folios de privacidad.

`017_lex_dialog.sql` agrega los UUID públicos e instala una guía inicial en
los contextos que aún carecen de raíz publicada.

`018_purpose_evidence.sql` impide cambiar o eliminar una finalidad que ya
tiene consentimientos o cuyo Aviso ya entró en vigor; los cambios se publican en
una nueva versión del Aviso, con UUID nuevos. Las de un Aviso futuro se pueden
corregir mientras no tengan consentimientos.
Además, serializa el registro de un consentimiento con la edición concurrente de
su finalidad, para que no se confirme una edición sobre un consentimiento en curso.
