# Base de datos

Implementación de la persistencia políglota de LegalCode v2.0.

- `postgres/`: PostgreSQL 17, 43 tablas, restricciones, índices, migraciones y semillas.
- `mongodb/`: MongoDB 8.0, 7 colecciones, validadores JSON Schema, índices y semillas.
- `docs/`: matriz de autoridad, contratos de datos, invariantes y orden de implementación.

PostgreSQL es la autoridad transaccional. MongoDB es la autoridad del cuerpo documental versionado. No se permiten datos personales en MongoDB salvo UUID opacos de propietario cuando sean indispensables para ARCO.

## Desarrollo local

Con Docker activo, ejecuta en PowerShell desde la carpeta que contiene `compose.yaml` (`database/` en el proyecto completo).

```powershell
Copy-Item .env.example .env
# Edita .env con contraseñas locales antes de continuar.
docker compose --env-file .env -f compose.yaml up -d --wait
docker compose --env-file .env -f compose.yaml ps
```

Ejecuta la copia inicial una sola vez. PostgreSQL escucha en `127.0.0.1:5432`, con base `legalcode`. MongoDB escucha en `127.0.0.1:27017` y autentica la cuenta de arranque contra `admin`. Los puertos se pueden cambiar en `.env`.

Las credenciales de arranque tienen privilegios administrativos y se inicializan al crear los volúmenes. Las migraciones del primer bloque definirán el acceso de la aplicación. El comando `stop` conserva los datos de desarrollo.
