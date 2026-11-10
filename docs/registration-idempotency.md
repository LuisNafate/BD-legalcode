# Idempotencia de registro

[Migración propuesta](../postgres/migrations/draft/003_idempotency.sql). Añade `idempotency_record` como tabla de negocio complementaria al inventario del reporte v2. BD ejecuta `001_identity.sql`, `002_registration_evidence.sql` y luego `003_idempotency.sql`. La prueba de integración con Django sigue al DDL de identidad. El servicio de registro requiere además el DDL definitivo de `outbox_event` antes de habilitarse.

## Persistencia

| Campo | Tipo y regla |
|---|---|
| `scope` | `VARCHAR(100)`, identificador de operación. Valor inicial `identity.registration`. |
| `key_hash` | `BYTEA` de 32 bytes. SHA-256 de una llave opaca de alta entropía. PK compuesta con `scope`. |
| `request_hmac`, `hmac_key_version` | `BYTEA` de 32 bytes y `SMALLINT` positivo. HMAC-SHA-256 de la solicitud canónica y versión de la clave del servidor. |
| `status` | `PROCESSING` sin resultado, `COMPLETED` con UUID y HTTP 2xx, o `FAILED` con HTTP 4xx y código de error estable. |
| `resource_public_uuid`, `http_status`, `error_code` | `UUID`, `SMALLINT`, `VARCHAR(64)`. El UUID es opaco y la tabla admite distintas operaciones. El código de error se toma de un catálogo de la API. |
| `created_at`, `expires_at` | `TIMESTAMPTZ`. Retención inicial de 168 horas desde la reserva. Índice por expiración, alcance y hash para purgar por lotes. |

Backend valida el encabezado `Idempotency-Key` y exige una llave aleatoria por operación. Canonicaliza los campos que cambian el resultado, incluidos credencial, versión de Términos y finalidades ordenadas por UUID. Conserva el secreto HMAC fuera de la BD y mantiene disponibles las versiones anteriores mientras existan filas vigentes. Al comparar un reintento usa la versión guardada y comparación en tiempo constante. Persiste únicamente digests y metadatos mínimos.

## Adquisición y cierre

En una transacción PostgreSQL con aislamiento `READ COMMITTED`:

1. Intenta reservar con el SQL siguiente. Una fila devuelta da permiso para ejecutar el alta. La actualización solo reemplaza filas expiradas y reinicia tanto la huella como el resultado.

   ```sql
   INSERT INTO idempotency_record AS stored (scope, key_hash, request_hmac, hmac_key_version)
   VALUES ($1, $2, $3, $4)
   ON CONFLICT (scope, key_hash) DO UPDATE
   SET request_hmac = EXCLUDED.request_hmac,
       hmac_key_version = EXCLUDED.hmac_key_version,
       status = 'PROCESSING',
       resource_public_uuid = NULL,
       http_status = NULL,
       error_code = NULL,
       created_at = EXCLUDED.created_at,
       expires_at = EXCLUDED.expires_at
   WHERE stored.expires_at <= statement_timestamp()
   RETURNING scope, key_hash;
   ```

2. Si la reserva no devuelve fila, lee la existente con `SELECT ... FOR UPDATE` en una sentencia nueva. Si ya no existe o expiró entre sentencias, repite la adquisición. Si la huella difiere, devuelve `409 IDEMPOTENCY_KEY_REUSED` y conserva el resultado original. Con la misma huella devuelve el resultado almacenado. Si se vence el tiempo de espera del bloqueo durante la reserva, aborta la transacción y devuelve `409 IDEMPOTENCY_IN_PROGRESS` con `Retry-After`. En este flujo `PROCESSING` es un estado transitorio dentro de la transacción.
3. Tras reservar, crea cuenta, identidad, rol, aceptación de Términos, consentimientos y evento outbox de verificación. Actualiza la reserva a `COMPLETED` con HTTP `201` y UUID de cuenta, y confirma todo junto. El worker procesa el evento después del commit con el UUID del evento como clave de deduplicación.
4. Si hay un rechazo determinista que se quiera repetir, revierte primero cualquier escritura de negocio con un savepoint y guarda `FAILED` con el HTTP 4xx y su código. Ante errores transitorios o inesperados, revierte la transacción completa incluida la reserva. En Django captura el fallo de un savepoint fuera de su bloque `atomic()` interno.

Para repetir exactamente un éxito con los datos guardados, se propone que el `201` de registro devuelva solo `account_uuid`. El borrador OpenAPI devuelve un objeto `Account`. Backend debe acordar ese ajuste antes de cerrar el contrato, porque reconstruir un perfil mutable podría cambiar la respuesta de un reintento. Para errores repetibles usa un código de catálogo con respuesta estable. Los conflictos por reutilizar una llave nunca reemplazan el resultado previo.

## Expiración y sesiones

Programa [la purga](../postgres/maintenance/purge_expired_idempotency.sql) con un rol de mantenimiento. Borra hasta 1000 filas expiradas por transacción, omite filas bloqueadas y deja vigentes las demás. Ejecuta lotes cortos hasta que no haya más filas disponibles y repite periódicamente. Tras expirar, la llave puede volver a reservarse. La unicidad del correo se sigue aplicando.

`django_session` puede ser una tabla técnica administrada exclusivamente por las migraciones de `django.contrib.sessions` si se usa el motor de sesiones en BD. En el orden acordado, ejecuta `migrate sessions` después de registrar el estado de `accounts.UserAccount`. El rol migrador de Django gestiona sus tablas técnicas y el rol de ejecución recibe permisos de datos. Programa `clearsessions` como tarea separada. [Documentación oficial de Django 5.2](https://docs.djangoproject.com/en/5.2/topics/http/sessions/).

## Pruebas adversariales

- [Suite SQL](../postgres/tests/hito1_idempotency.sql) para unicidad por alcance, longitudes, combinaciones de estado y resultado, repetición, discrepancia de huella, expiración y rollback con un outbox de prueba. Desde la carpeta que contiene `compose.yaml`, ejecuta `psql -X -v ON_ERROR_STOP=1 -f postgres/tests/hito1_idempotency.sql` conectado a una base desechable con las tres migraciones aplicadas. Usa `-f` para que `\ir` pueda resolver el archivo de purga.
- En la integración HTTP, lanzar dos altas simultáneas con la misma llave y huella. Comprobar una cuenta, una identidad, una asignación, un juego de evidencias y un evento real de verificación. Repetir con huella diferente y comprobar `409` y el resultado original intacto.
- Forzar error después de insertar el evento y comprobar rollback de todas las tablas con el outbox real. Reintentar y comprobar que una sola alta llega a completarse.
- Reintentar antes y después de expirar, con purga concurrente. Verificar que no se elimina una reserva vigente y que la unicidad del correo sigue protegiendo el alta.
- Rotar el secreto HMAC con registros vigentes y comprobar que aún se distinguen reintentos válidos de solicitudes con cambios.
