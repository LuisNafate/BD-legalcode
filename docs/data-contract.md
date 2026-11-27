# Contrato de datos LegalCode v2.0

## Autoridad

| Dominio | Fuente de verdad | Referencia secundaria |
|---|---|---|
| Cuenta, OAuth, roles y perfil | PostgreSQL | `owner_user_uuid` opaco en MongoDB solo cuando sea imprescindible |
| Documentos legales, consentimientos y ARCO | PostgreSQL | Ninguna |
| Cursos, versiones, niveles y banco de maestría | PostgreSQL | Manifiestos/publicaciones en MongoDB |
| Fuentes legales y sustento RN-02 | PostgreSQL | UUID copiados en `legal_basis` documental |
| Cuerpo de reactivos, glosario y plantillas del auditor | MongoDB | Registro UUID, colección y checksum en PostgreSQL |
| Intentos, vidas, respuestas, estrellas y calificaciones | PostgreSQL | MongoDB aporta la revisión inmutable evaluada |
| Constancias y metadatos de archivos | PostgreSQL + almacenamiento S3 | MongoDB no conserva datos del titular |
| Proyecto y encabezado de auditoría | PostgreSQL | Snapshot histórico por `run_uuid` en MongoDB |
| Expresiones y diálogos de Lex | PostgreSQL | Ninguna |

## PostgreSQL 17 - 44 tablas de negocio

1. Identidad/acceso: `user_account`, `auth_identity`, `role`, `user_role`.
2. Privacidad: `legal_document`, `processing_purpose`, `consent`, `document_acceptance`, `privacy_request`, `non_working_day`, `suppression_ledger`.
3. Cursos/contenido: `course`, `course_version`, `level`, `legal_code`, `legal_source`, `document_revision_registry`, `revision_legal_basis`, `level_item_ref`, `mastery_pool_item`.
4. Aprendizaje: `course_enrollment`, `learning_attempt`, `attempt_item`, `attempt_answer`, `level_progress`, `course_progress`.
5. Constancias/logros: `certificate`, `generated_document`, `achievement`, `user_achievement`.
6. Auditor: `software_project`, `audit_run`, `audit_trait`, `audit_run_trait`.
7. Lex: `lex_expression`, `lex_dialog_node`, `lex_dialog_option`.
8. Administración/integración: `import_batch`, `import_error`, `outbox_event`, `processed_command`, `security_event`, `admin_audit_log`.
9. Idempotencia de API: `idempotency_record`, incorporada después del reporte v2.

El inventario completo del reporte tiene 43 tablas e incluye `processed_command`. Con idempotencia son 44 tablas de negocio. El registro técnico `schema_migration` lleva el total físico a 45 antes de las tablas técnicas Django.

## MongoDB 8.0 - 7 colecciones

- `exercise_versions`
- `level_manifests`
- `course_publications`
- `glossary_entry_versions`
- `audit_template_versions`
- `audit_run_snapshots`
- `processed_events`

Cada documento publicado incluye UUID de negocio, `revision`, `schema_version`, `status`, `checksum`, fechas y `legal_basis` cuando RN-02 aplica. `answer_spec` nunca se proyecta al cliente antes de responder.

## Invariantes no negociables

- UUID compartido generado por Django; `ObjectId` nunca es llave de negocio cruzada.
- Revisiones publicadas son inmutables y el checksum SHA-256 debe coincidir en ambos motores.
- RN-02: ejercicio, glosario o plantilla publicada requiere al menos una `legal_source` publicada.
- Nivel publicado: exactamente 10 reactivos válidos.
- Maestría: 20 reactivos por intento, banco mínimo 40 y al menos 20 fuera de niveles.
- Idempotencia por `attempt_answer.idempotency_key`; reintentar HTTP no descuenta otra vida.
- `best_stars` y `best_score` nunca disminuyen.
- Una sola constancia `VALID` por usuario y versión de curso.
- Una cancelación ARCO no cierra hasta completar PostgreSQL, MongoDB, archivos y `suppression_ledger`.
