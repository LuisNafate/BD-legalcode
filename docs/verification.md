# Evidencia de verificación

Fecha de ejecución: 2026-11-27.

El comando `./run-tests.ps1` terminó con código 0 sobre contenedores PostgreSQL 17 y MongoDB 8. Las doce migraciones se aplicaron en una base vacía. El segundo pase del migrador comprobó hashes y omitió los archivos ya aplicados. El instalador de colecciones e índices se ejecutó dos veces.

| Prueba de integración | Resultado |
|---|---|
| Inventario de 44 tablas de negocio, registro técnico y 7 colecciones | Aprobada |
| Validadores de manifiestos, publicaciones, glosario, plantillas y snapshots | Aprobada |
| Los cuatro tipos de reactivo y respuesta con opción inexistente | Aprobada |
| Publicación con 9 reactivos, banco de 39 y revisión sin fuente | Rechazadas correctamente |
| Inmutabilidad de versión y revisión | Aprobada |
| Respuesta repetida y conflicto de payload | Aprobada |
| Mejor resultado conservado al repetir con peor nota | Aprobada |
| Maestría bloqueada antes de niveles y habilitada al terminar | Aprobada |
| Curso de 90 en actividades y 100 en maestría = 96 | Aprobada |
| Constancia única y rectificación del nombre por reemisión | Aprobada |
| Tercer error cierra intento con cero vidas | Aprobada |
| Auditoría de proyecto ajeno, snapshot incompleto e importación con errores | Rechazadas correctamente |
| Calendario inhábil y cierre ARCO sin ledger | Aprobada |
| Propiedades desconocidas, tipo inválido y checksums | Aprobada |
| Rol de aplicación sin DDL, DELETE de cuentas ni acceso al historial de migraciones | Aprobada |
| Dos consumidores y recuperación tras rollback | Aprobada |

Las 11 pruebas de integración contienen varias comprobaciones cada una. También pasaron las tres suites SQL iniciales de identidad, idempotencia y outbox. Estas últimas prueban restricciones, expiración, rollback del alta completa, reserva del worker, reintento, agotamiento y cierre.

La evidencia valida el esquema y las utilidades de BD en entornos desechables. Correo, HTTP, almacenamiento, recuperación cifrada y supresión efectiva en los tres almacenes requieren las pruebas de los servicios integrados. Los datos de ensayo son sintéticos.
