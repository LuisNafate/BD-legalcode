# Outbox de verificación de correo

Aplica `004_outbox.sql` después de `003_idempotency.sql`. El evento de alta se crea dentro de la misma transacción que la cuenta, la identidad, el rol, las aceptaciones, los consentimientos y el resultado de idempotencia.

```sql
INSERT INTO outbox_event (event_uuid, event_type, aggregate_uuid)
VALUES ($1, 'identity.registration.email_verification_requested', $2);
```

`$1` es el UUID nuevo del evento generado por Django y `$2` es el UUID público de la cuenta. PostgreSQL acepta un solo evento inicial por cuenta y exige un payload vacío para ese tipo. La dirección se consulta en la cuenta al procesar el evento. El worker comprueba que siga pendiente de verificación y usa el mecanismo de verificación del backend. Una cuenta dada de baja o con un correo sustituido debe invalidar el enlace correspondiente. Si se habilita el reenvío, requiere su propio evento y clave.

## Consumo y recuperación

1. Ejecuta `SELECT * FROM claim_outbox_event('identity.registration.email_verification_requested')` y confirma la transacción antes de contactar al proveedor. La función toma una fila disponible por llamada y asigna una reserva de cinco minutos con `lease_uuid`. Si devuelve cero filas, aplica la espera normal del worker. Una reserva expirada en el último intento se marca `DEAD`.
2. Usa `event_uuid` como clave idempotente en el proveedor y mantén el mismo mensaje en los reintentos. Configura el tiempo límite de envío por debajo de la reserva. Si el proveedor acepta la petición pero el worker cae antes de confirmar, PostgreSQL permite volver a intentar y el proveedor debe deduplicar. Comprueba la ventana de deduplicación del proveedor antes de activar reenvíos manuales o tareas de recuperación.
3. Registra el resultado con `finish_outbox_event(event_uuid, lease_uuid, true)` o `finish_outbox_event(event_uuid, lease_uuid, false, 'PROVIDER_UNAVAILABLE')`. Si devuelve `false`, la reserva ya no permite cerrar el evento. Los fallos programan reintentos de 1, 2, 4 y 8 minutos. Tras cinco intentos fallidos el evento pasa a `DEAD`. Guarda solo un código de error de catálogo.

`SENT` registra el fin del trabajo, por ejemplo aceptación por el proveedor o descarte porque la verificación ya no aplica. Backend debe registrar el motivo del descarte en su observabilidad. PostgreSQL coordina la entrega y permite reintentos. La deduplicación del efecto externo depende del proveedor.

La prueba SQL cubre duplicados, exclusión de secretos en el evento inicial, reserva activa, recuperación tras expirar, cierre por una reserva antigua, reintentos y agotamiento. La prueba de idempotencia fuerza un rollback con las tablas reales. Backend debe añadir pruebas concurrentes de HTTP y del worker con un proveedor simulado, incluida una caída entre el envío y el cierre.
