# LegalCode · Base de datos

![PostgreSQL 17](https://img.shields.io/badge/PostgreSQL-17-336791)
![MongoDB 8](https://img.shields.io/badge/MongoDB-8.0-47A248)
![Migraciones](https://img.shields.io/badge/migraciones-18-087744)

Persistencia de cursos de derecho digital, aprendizaje, constancias y diagnósticos normativos. Implementa las 43 tablas del reporte v2, una tabla adicional de idempotencia y siete colecciones documentales.

## Cobertura

| Área | Implementación |
|---|---|
| Identidad, RBAC, documentos y consentimientos | Migraciones 001 y 002 |
| Idempotencia, outbox, reservas y reintentos | 003 y 004 |
| Cursos, versiones, fuentes legales, niveles y banco | 005 |
| Intentos, respuestas y progreso | 006 |
| Archivos, constancias y logros | 007 |
| Auditor, Lex, importaciones y bitácoras | 008 |
| Calendario ARCO, solicitudes y registro de supresiones | 009 |
| Publicación, inmutabilidad y evidencia | 010 |
| Inicio de intentos y registro idempotente de respuestas | 011 |
| Integridad operativa y programación de cancelaciones | 012 |
| Inmutabilidad de finalidades con consentimientos | 018 |
| MongoDB | Siete validadores estrictos, índices y TTL |
| Comprobaciones | Suites SQL e integración PostgreSQL 17–MongoDB 8 |

`schema_migration` registra el nombre, hash y fecha de cada migración aplicada y lleva el total físico a 45 tablas. Los modelos Django de negocio se mapean como no administrados. Las tablas técnicas de Django se crean con sus migraciones.

```mermaid
flowchart LR
    API["Backend Django"] --> PG["PostgreSQL 17"]
    API --> Mongo["MongoDB 8"]
    PG --> Outbox["Outbox y worker"]
    Outbox --> Mongo
    Outbox --> Correo["Verificación de correo"]
    API --> Archivos["Almacenamiento privado"]
    Reconciliador["UUID y checksum"] --> PG
    Reconciliador --> Mongo
```

## Prueba reproducible

Requiere Docker activo, PowerShell y uv. Desde esta carpeta:

```powershell
./run-tests.ps1
```

El comando inicia contenedores temporales con puertos locales aleatorios y verifica las versiones de motor, las migraciones, validadores, índices y recorridos. Al terminar elimina sus contenedores desechables. Las cuentas, fuentes y ejercicios de la prueba son sintéticos.

## Instalación local

```powershell
Copy-Item .env.example .env
# Edita las contraseñas de .env.
docker compose --env-file .env -f compose.yaml up -d --wait
python -m pip install -r requirements.txt
# Configura POSTGRES_DSN y MONGO_URI desde las credenciales de tu entorno.
python tools/migrate.py
```

El migrador serializa los despliegues, registra cada archivo aplicado y rechaza cambios de hash en archivos previamente aplicados. Los scripts 001–012 conservan la ruta `postgres/migrations/draft/` usada por el primer hito. En bases que aplicaron manualmente 001–004, compara el esquema antes de incorporar el registro técnico. Ejecuta el migrador sobre una base vacía o con su historial técnico.

Aplica los catálogos y metadatos de los tres cursos desde PostgreSQL:

```powershell
# Con psql configurado para conectarse al entorno de destino.
psql -X -v ON_ERROR_STOP=1 -f postgres/seeds/001_catalogs.sql
psql -X -v ON_ERROR_STOP=1 -f postgres/seeds/002_courses.sql
# Solo desarrollo: Aviso 1.2, Términos 1.0 y finalidades del registro.
psql -X -v ON_ERROR_STOP=1 -f postgres/seeds/003_registration_documents.sql
python mongodb/schemas/install.py --database legalcode
```

El catálogo inicial incluye LFDA, LFPDPPP y LFEA. Los artículos, reactivos, Términos y Aviso de Privacidad se cargan con sus versiones aprobadas mediante el flujo editorial de Backend.

Las cuentas de arranque de Compose tienen privilegios administrativos para inicialización local. `postgres/security.sql` prepara roles técnicos y permisos después de las migraciones de negocio. Asigna credenciales y pertenencia de roles mediante la configuración del entorno. `mongodb/security.js` prepara un publicador que puede leer e insertar revisiones. El mantenimiento ARCO usa una cuenta separada autorizada para retirar snapshots personales.

## Integración con Backend

- [Contrato relacional y documental](docs/data-contract.md)
- [Hito 1 y mapeo de identidad](docs/hito-1.md)
- [Idempotencia del registro](docs/registration-idempotency.md)
- [Outbox de verificación](docs/registration-outbox.md)
- [Funciones, validación y operación](docs/integration.md)

La API autoriza por propietario, evalúa `answer_spec` en servidor y usa proyecciones públicas de MongoDB. La publicación compara ambos motores antes de mostrar una versión. El reconciliador detecta faltantes, huérfanos y discrepancias.

## Referencia

El modelo implementa el reporte técnico LegalCode v2.0 entregado el 01/11/2026, junto con los acuerdos posteriores de identidad e idempotencia. La aplicación completa requiere conectar servicios HTTP, workers, almacenamiento y correo a estos contratos. La recuperación de respaldos y la supresión entre almacenes se ensayan con esos servicios durante la integración.

## Licencia

El código original de LegalCode se distribuye bajo la [licencia MIT](LICENSE). La marca, los documentos legales y los materiales de terceros conservan sus derechos y condiciones de uso.
