# Base de datos

Implementación de la persistencia políglota de LegalCode v2.0.

- `postgres/`: PostgreSQL 17, 43 tablas, restricciones, índices, migraciones y semillas.
- `mongodb/`: MongoDB 8.0, 7 colecciones, validadores JSON Schema, índices y semillas.
- `docs/`: matriz de autoridad, contratos de datos, invariantes y orden de implementación.

PostgreSQL es la autoridad transaccional. MongoDB es la autoridad del cuerpo documental versionado. No se permiten datos personales en MongoDB salvo UUID opacos de propietario cuando sean indispensables para ARCO.
