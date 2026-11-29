# Integración del esquema completo

## Inventario y cambios respecto al reporte

Existen 44 tablas de negocio y siete colecciones. `processed_command`, descrita en la página 21 del reporte, se incorpora al inventario que la omitía. `idempotency_record` es la tabla adicional acordada con Backend. `schema_migration` es un registro técnico adicional.

El mapeo aprobado de `user_account` se conserva. Las entidades expuestas por API usan UUID. Se añadió `public_uuid` a versiones, archivos e importaciones para evitar exponer sus PK internas. Se añadieron referencias de archivo en constancias y checksums de snapshots para comprobar sus enlaces.

Para niveles y cursos publicados, el contenido y el orden son inmutables. Las revisiones de fuentes legales pueden pasar a `SUPERSEDED` conservando su contenido histórico. RN-02 se comprueba al publicar una revisión contra una fuente publicada, y la FK conserva la referencia histórica tras una reforma.

## Aprendizaje

Primero el servicio valida manifiesto, checksum y revisiones en MongoDB. En la misma operación de inicio llama:

```sql
SELECT start_learning_attempt(user_id, course_version_id, level_id, attempt_uuid);
```

`level_id = NULL` inicia maestría. Se valida la cuenta activa y el desbloqueo, se congelan 10 o 20 revisiones, y el UUID del intento permite reintentar su creación. Una versión retirada conserva sus intentos existentes y bloquea inicios nuevos.

Después de evaluar la respuesta contra el contenido documental en el servidor, llama:

```sql
SELECT record_attempt_answer(user_id, attempt_item_id, idempotency_key, submitted_answer, evaluated_correct);
```

La función bloquea la cuenta y el intento, rechaza respuestas fuera de orden, conserva la primera respuesta definitiva y calcula vidas, cierre, score y estrellas. Actualiza el mejor progreso y la nota ponderada. Una respuesta repetida con misma llave y contenido devuelve su identificador anterior. El booleano de evaluación viene del servicio de Backend, que es la única vía de acceso para el cliente.

La constancia se emite una sola vez por usuario y versión mediante el índice único parcial. La emisión PDF y su hash se registran en `generated_document`. Una rectificación emite una constancia nueva y marca la anterior `REPLACED`.

## Contenido y MongoDB

`mongodb/schemas/install.py` instala validadores e índices de forma repetible. El cliente PyMongo usa `uuidRepresentation="standard"`. El validador BSON comprueba tipo binario y el publicador debe suministrar UUID de subtipo 4. Las siete colecciones rechazan propiedades raíz desconocidas y los documentos publicados exigen fecha de publicación.

`tools/documents.py` define checksum SHA-256 sobre Extended JSON canónico, claves ordenadas y UTF-8. Excluye únicamente `_id` y `checksum`. Valida correspondencias de respuestas, IDs de opciones, pares completos, pesos y referencias a preguntas anteriores. Este procedimiento forma parte del contrato del publicador. Las revisiones se insertan de nuevo y el rol `legalcode_publisher` carece de permiso para actualizarlas.

`legal_basis` documental usa objetos `source_uuid`, `revision` e `is_primary`. Las fuentes siguen en PostgreSQL. El cuerpo de los ejercicios, el glosario y las preguntas del auditor se conserva en MongoDB.

El publicador crea el documento, registra la revisión en borrador y su fundamento relacional, y publica después de verificar la correspondencia. La versión de curso requiere exactamente 10 elementos por nivel y al menos 40 en el banco, con al menos 20 ajenos a niveles. Verifica `level_manifests` y `course_publications` antes de servir el curso. La BD relacional puede verificar sus referencias internas. La lectura cruzada corresponde al publicador.

Ejecuta `python tools/reconcile.py` con `POSTGRES_DSN`, `MONGO_URI` y `MONGO_DATABASE` configurados. Devuelve incidencias de UUID, ObjectId, checksum o fundamento. MongoDB aplica el evento y su fila `processed_events` en una transacción cuando se usa un replica set como Atlas. Conserva el registro de eventos mientras existan eventos que puedan volver a entregarse.

## Privacidad y operaciones

- `add_working_days` calcula plazos con fines de semana y `non_working_day`. Carga el calendario aprobado para el año y jurisdicción del piloto.
- `privacy_request` asigna 20 días hábiles al recibir una solicitud y 15 al registrar su respuesta. La ampliación de respuesta solo se concede una vez.
- `schedule_cancellation(request_id)` programa el bloqueo de 30 días de una cancelación respondida y actualiza cuenta y solicitud en la misma transacción. Backend revoca sesiones en esa transacción o de forma idempotente.
- Al vencer el plazo, Backend suprime credenciales, perfil, archivos y snapshots, registra `suppression_ledger` y replica el registro fuera de los respaldos. La cuenta usa el marcador de contraseña inutilizable de Django. La solicitud solo se completa cuando los tres almacenes están confirmados y existe el ledger.
- `postgres/maintenance/retention.sql` cubre purga de eventos de seguridad, candidatos a aviso de inactividad y cancelaciones vencidas. `purge_expired_idempotency.sql` purga llaves expiradas en lotes.
- Las importaciones se validan completas antes de la transacción de aplicación. Un error revierte esa transacción y se registra en otra. Los registros importados en MongoDB o las fuentes legales se publican junto con un lote `APPLIED`.

En Supabase, la combinación de RLS sin políticas del reporte bloquearía al rol de ejecución no propietario. Define políticas para `legalcode_app` al habilitar RLS y prueba el rol. La aplicación sigue autorizando por propietario. Se revocan accesos públicos y el acceso directo del cliente a las tablas.

## Recuperación y verificación antes del piloto

Mantén dumps coordinados de ambos motores y un registro externo de su fecha, esquema y últimos eventos de outbox. Cifra los respaldos en el almacén y verifica la recuperación en un entorno aislado. Tras restaurar, reaplica el ledger externo de supresiones antes de permitir acceso, reproduce eventos pendientes y ejecuta reconciliación. Comprueba UUID, hashes, conteos y archivos. Los objetivos de recuperación del reporte se miden en ese ensayo operativo.

Con la restauración aislada, apunta las variables libpq `PGHOST`, `PGDATABASE` y
`PGUSER` a esa copia y usa un archivo de contraseñas con permisos restringidos.
Obtén del almacén externo el listado vigente de UUID suprimidos como un arreglo
JSON y su SHA-256 de una fuente de confianza externa al respaldo.

```powershell
python postgres/maintenance/verify_restored_suppressions.py ledger.json --sha256 $huellaExterna
python postgres/maintenance/verify_restored_mongo.py ledger.json --sha256 $huellaExterna --database $copiaMongo
```

Configura `MONGO_URI` con el acceso de lectura a la restauración aislada.
Cada verificador sale con código 1 si reaparecen datos de una cuenta suprimida
y con código 2 si falla la validación del ledger o la consulta. El de MongoDB
comprueba la colección `audit_run_snapshots`. Un código 0 en ambos permite
continuar con las comprobaciones de almacenamiento de objetos y sesiones antes de reabrir el servicio.

El comando `run-tests.ps1` verifica el esquema en motores 17/8. Incluye publicación, banco, historial inmutable, idempotencia, vidas, progreso, maestría, constancias, dueño de auditoría, snapshots, errores de importación, plazos, supresión, esquemas MongoDB y exclusión de trabajadores concurrentes. Las pruebas HTTP, correo real, permisos del proveedor, almacenamiento y restauración se verifican al integrar Backend.
