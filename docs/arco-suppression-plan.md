# Plan de supresión ARCO

Usa las variables libpq de una copia aislada y un rol de solo lectura. Con
`psycopg` instalado, ejecuta desde `database`:

```powershell
python postgres/maintenance/plan_arco_suppression.py $uuidSolicitud
```

El plan exige una cancelación respondida, vencida y sin otra cancelación
bloqueada o en ejecución para esa cuenta. También admite revisar una
supresión en ejecución tras la anonimización confirmada en PostgreSQL.
Devuelve confirmaciones ya registradas y dos conteos de referencias conocidas.
No registra avances, reserva trabajos ni devuelve claves de almacenamiento.

El código 1 indica que la solicitud no es elegible. El 2 indica que no se pudo
consultar la copia. El 0 permite revisar el plan. Antes de ejecutar supresión
es necesario comprobar los objetos reales, buscar todos los snapshots por
titular, invalidar sus sesiones y conservar evidencia de reconstrucción en un
registro externo. Las confirmaciones de PostgreSQL no certifican por sí solas
que las acciones externas se hayan ejecutado.
