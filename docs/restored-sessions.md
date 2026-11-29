# Comprobación de sesiones restauradas

Verifica la copia aislada de PostgreSQL con Django y psycopg instalados. Usa
las variables libpq para esa copia y proporciona en `DJANGO_SECRET_KEY` la
clave de firma de sus sesiones por un canal de secretos autorizado.

```powershell
python postgres/maintenance/verify_restored_sessions.py ledger.json --sha256 $huellaExterna
```

El código 1 indica sesiones vigentes de cuentas suprimidas. El código 2 indica
que alguna sesión vigente no se pudo verificar o que falló la consulta o el
ledger. Si faltan claves históricas de firma, mantén el servicio cerrado hasta
invalidar las sesiones de la copia aislada y repetir la comprobación. El comando
solo lee y devuelve conteos. Completa también PostgreSQL, MongoDB y objetos.
