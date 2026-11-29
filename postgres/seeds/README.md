# Semillas PostgreSQL

Catálogos mínimos: roles, códigos legales, logros, finalidades y documentos legales de prueba. No incluir datos personales reales.

`003_registration_documents.sql` carga, solo para desarrollo, el Aviso de Privacidad 1.2, los Términos 1.0 y las finalidades del registro: las cinco primarias y las dos secundarias con casilla en la p. 5 del Aviso. Es idempotente y no modifica filas existentes. Antes de insertar compara los intervalos de vigencia de cada tipo, incluidas las versiones que entran en vigor en el futuro: si dos se superponen ahora o más adelante, se detiene sin insertar ni modificar nada y los nombra, porque el registro respondería 503. Los intervalos contiguos se aceptan; para resolverlo, ajusta `effective_to` de la versión anterior al inicio de la siguiente y repite. Pendiente: decidir el tratamiento de «estadísticas agregadas y disociadas», la URL de los Términos y el SHA-256 oficial de cada documento.
