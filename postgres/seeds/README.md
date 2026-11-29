# Semillas PostgreSQL

Catálogos mínimos: roles, códigos legales, logros, finalidades y documentos legales de prueba. No incluir datos personales reales.

`003_registration_documents.sql` carga, solo para desarrollo, el Aviso de Privacidad 1.2, los Términos 1.0 y las finalidades del registro: las cinco primarias y las dos secundarias con casilla en la p. 5 del Aviso. Es idempotente y no modifica filas existentes. Si todavía no cargó su versión de un tipo y la base ya tiene otra versión vigente de ese tipo, se detiene sin insertar nada, porque el registro respondería 503 con dos documentos vigentes; cierra antes esa versión con `effective_to`. Pendiente: decidir el tratamiento de «estadísticas agregadas y disociadas», la URL de los Términos y el SHA-256 oficial de cada documento.
