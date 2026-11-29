# Semillas PostgreSQL

Catálogos mínimos: roles, códigos legales, logros, finalidades y documentos legales de prueba. No incluir datos personales reales.

`003_registration_documents.sql` carga, solo para desarrollo, el Aviso de Privacidad 1.2, los Términos 1.0 y las finalidades del registro: las cinco primarias y las dos secundarias con casilla en la p. 5 del Aviso. Es idempotente y no modifica filas existentes. Si al terminar quedarían dos documentos vigentes del mismo tipo, porque otra versión ya estaba vigente o apareció después de cargarla, se detiene sin insertar ni modificar nada y los nombra, porque el registro respondería 503; cierra la versión que sobra con `effective_to` y repite. Pendiente: decidir el tratamiento de «estadísticas agregadas y disociadas», la URL de los Términos y el SHA-256 oficial de cada documento.
