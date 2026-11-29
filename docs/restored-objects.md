# Comprobación de objetos restaurados

En el almacén externo de supresión conserva un manifiesto de las claves de
objetos suprimidos, sin nombres de personas ni contenidos. Para el ensayo usa
el nombre del bucket aislado de destino. El manifiesto es un objeto JSON con
`bucket` y `object_keys`, un arreglo de claves exactas. Obtén el SHA-256 de
la copia vigente de una fuente de confianza externa a la restauración.

Con `boto3` instalado, configura el endpoint S3 y un perfil de solo lectura
con permisos para comprobar el bucket y sus objetos. Ejecuta desde `database`:

```powershell
python postgres/maintenance/verify_restored_objects.py objetos.json --sha256 $huellaExterna --bucket $copiaAislada
```

El código 1 indica que reapareció un objeto y el 2 que la huella, el destino o
los permisos impidieron una comprobación fiable. El código 0 cubre solo las
claves vigentes de ese manifiesto. Si el almacén conserva versiones históricas,
verifícalas por separado antes de reabrir. Completa también las verificaciones de
PostgreSQL, MongoDB y sesiones.
