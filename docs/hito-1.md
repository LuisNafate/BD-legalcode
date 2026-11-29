# Hito 1 de base de datos

El borrador implementa identidad, RBAC y evidencia de registro según las secciones 2.4.1, 2.4.2 y 3.1 del reporte v2. Ejecuta `001_identity.sql` antes de `002_registration_evidence.sql`. Cada archivo tiene su propia transacción.

La [migración de idempotencia](registration-idempotency.md) añade `003_idempotency.sql` después de esos dos scripts. Aplica a continuación `004_outbox.sql` para el [evento de verificación](registration-outbox.md).

| Tabla | Tipos clave | Restricciones |
|---|---|---|
| `user_account` | ID `BIGINT IDENTITY`, `public_uuid UUID`, `email CITEXT`, `password_hash VARCHAR(128)`, fechas `TIMESTAMPTZ` | UUID y correo únicos. Correo obligatorio salvo al anonimizar, cuando queda nulo. Declaración de mayoría de edad obligatoria. Estados y opciones de perfil controlados. Contador no negativo y fecha obligatoria para supresión programada. |
| `auth_identity` | ID `BIGINT IDENTITY`, usuario `BIGINT`, proveedor y sujeto `VARCHAR` | FK a cuenta. Proveedor `LOCAL` o `GOOGLE` y par proveedor/sujeto único. |
| `role`, `user_role` | Rol `SMALLINT`, usuario y asignador `BIGINT` | Catálogo `USER` y `ADMIN`. Asignación única por usuario y rol con FKs. |
| `legal_document` | ID `SMALLINT IDENTITY`, versión `VARCHAR(10)`, SHA-256 `CHAR(64)`, vigencia `TIMESTAMPTZ` | Tipo y versión únicos, hash hexadecimal y fin posterior al inicio. |
| `processing_purpose` | ID y documento `SMALLINT`, código `VARCHAR(40)`, descripción `TEXT` | Solo Aviso de Privacidad. Código único por aviso y tipo `REQUIRED` u `OPTIONAL`. |
| `document_acceptance` | Usuario `BIGINT`, documento `SMALLINT`, aceptación `TIMESTAMPTZ` | PK compuesta usuario/documento. Solo acepta Términos. |
| `consent` | ID `BIGINT IDENTITY`, usuario `BIGINT`, finalidad `SMALLINT`, fechas `TIMESTAMPTZ` | FKs, canal controlado, revocación cronológica y un consentimiento activo por usuario y finalidad. La renovación conserva el historial. |

Las dos FKs por tipo usan una columna generada de valor constante. El ORM puede omitirla en sus escrituras. Django genera los `public_uuid` de cuentas, documentos y finalidades antes de insertarlos. Son obligatorios y únicos por tabla. Los IDs numéricos siguen siendo internos. El valor inicial `INACTIVE` sigue el flujo de confirmación del correo del reporte.

## Mapeo incorporado al borrador

- BD aplica exclusivamente el DDL de negocio. Django mapeará `accounts.UserAccount` con `managed = False`, `db_table = "user_account"` y `BigAutoField` como PK interna. La migración Django de estado se registra después de aplicar y verificar los dos scripts SQL y antes de cualquier migración que dependa de `AUTH_USER_MODEL`.
- `password` mapea a `password_hash VARCHAR(128) NOT NULL`. Esto cambia la nulabilidad del reporte v2. Para cuentas sin contraseña local y cuentas anonimizadas, el servicio usa `set_unusable_password()`. La suite SQL verifica que la columna rechaza `NULL`. La conducta del autenticador debe probarse al incorporar el modelo.
- `last_login TIMESTAMPTZ NULL` corresponde al campo de `AbstractBaseUser`. `last_activity_at` sigue siendo la fecha de actividad para retención.
- `status` determina `is_active` y `role` / `user_role` conservan la autoridad RBAC. El modelo no usará `PermissionsMixin` ni el admin nativo en este hito.

## Prueba con Docker

Ejecuta desde la carpeta que contiene `compose.yaml`, con un `.env` local configurado según el README de BD. El ejemplo genera un nombre de base de prueba nuevo en cada ejecución.

```powershell
$compose = @('compose', '--env-file', '.env', '-f', 'compose.yaml')
$testDb = 'legalcode_hito1_' + [guid]::NewGuid().ToString('N')
docker @compose up -d --wait
if ($LASTEXITCODE) { throw 'Docker Compose no inició los motores' }
docker @compose exec -T postgres createdb -U legalcode_dev $testDb
if ($LASTEXITCODE) { throw 'No se creó la base de prueba' }

$sqlFiles = @(
    'postgres/migrations/draft/001_identity.sql'
    'postgres/migrations/draft/002_registration_evidence.sql'
    'postgres/migrations/draft/003_idempotency.sql'
    'postgres/migrations/draft/004_outbox.sql'
    'postgres/tests/hito1_constraints.sql'
    'postgres/tests/hito1_outbox.sql'
)
foreach ($sqlFile in $sqlFiles) {
    Get-Content -Raw $sqlFile |
        docker @compose exec -T postgres psql -X -v ON_ERROR_STOP=1 -U legalcode_dev -d $testDb
    if ($LASTEXITCODE) { throw "Falló $sqlFile" }
}
$suiteDir = "/tmp/$testDb"
docker @compose exec -T postgres mkdir -p $suiteDir
if ($LASTEXITCODE) { throw 'No se pudo preparar la carpeta de pruebas' }
docker @compose cp postgres/tests "postgres:${suiteDir}/tests"
if ($LASTEXITCODE) { throw 'No se pudieron copiar las pruebas' }
docker @compose cp postgres/maintenance "postgres:${suiteDir}/maintenance"
if ($LASTEXITCODE) { throw 'No se pudo copiar la purga' }
docker @compose exec -T postgres psql -X -v ON_ERROR_STOP=1 -U legalcode_dev -d $testDb -f "$suiteDir/tests/hito1_idempotency.sql"
if ($LASTEXITCODE) { throw 'Falló la prueba de idempotencia' }
docker @compose exec -T postgres psql -X -U legalcode_dev -d $testDb -c 'SELECT count(*) FROM user_account;'
```

Las suites revierten sus transacciones. El conteo final esperado es cero. El comando `run-tests.ps1` de la raíz de BD verifica las dieciocho migraciones en PostgreSQL 17 y los siete validadores MongoDB 8. Incluye las suites SQL iniciales y los recorridos de integración descritos en `integration.md`.

## Acuerdos pendientes con Backend

1. El usuario aprobó provisionalmente el mapeo de `last_login`, la PK interna, `password_hash NOT NULL` y el modelo Django no administrado. Backend ejecuta su comprobación de integración contra el esquema instalado.
2. Para `LOCAL`, Backend asigna `provider_subject = str(public_uuid)` en formato UUID canónico con guiones. El [contrato de idempotencia](registration-idempotency.md) documenta retención, colisiones y el manejo de `django_session` como tabla técnica.
3. Confirmar la transacción de alta y el control de versiones vigentes. El servicio debe exigir Términos vigentes y todas las finalidades necesarias en la misma transacción que crea la cuenta y su rol. La cuenta pasa a `ACTIVE` tras verificar el correo según el reporte. El bloqueo tras fallos y el control de asignación `ADMIN` requieren lógica de servicio y pruebas de integración.
4. Acordar permisos de ejecución por rol técnico, protección de la evidencia y de versiones ya publicadas, cambios de vigencia, actualización de `updated_at` y aprovisionamiento administrativo antes de promover el borrador. Las semillas actuales contienen códigos de rol. Las cuentas reales, textos legales publicados, solicitudes ARCO y validadores MongoDB se incorporan por separado.
