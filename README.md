# AIMWALL · Catálogo de compatibilidad

Este repositorio contiene **únicamente datos públicos de compatibilidad firmados digitalmente** para AIMWALL. No contiene código fuente de AIMWALL, claves privadas ni ejecutables.

- `catalog.json`: sobre firmado que descargan los clientes de AIMWALL desde  
  `https://raw.githubusercontent.com/fabian4613/aimwall-compatibility/main/catalog.json`
- `catalog-source.json`: origen legible de los complementos por versión de Roblox.
- `catalog-public.xml`: clave pública RSA-3072 usada por los clientes para verificar la firma.

## Qué contiene

Los complementos solo aportan campos internos que el volcado oficial de rbxoffsets omite o publica en cero para una compilación exacta de Roblox. Los valores ya presentes y distintos de cero en el volcado oficial siempre tienen prioridad y nunca son reemplazados por este catálogo.

Cada perfil se asocia al identificador exacto `version-<16 hexadecimales>`. Nunca se reutilizan offsets de otra compilación.

El sobre firmado tiene dos campos Base64: `payload` (el catálogo codificado en UTF-8) y `signature` (RSA-SHA256 sobre los bytes exactos de `payload`). Los clientes rechazan catálogos sin firma válida, con esquema incorrecto, valores no enteros o revisiones anteriores a la ya aceptada.

## Publicar una revisión

El operador edita `catalog-source.json` en su copia local, agrega o actualiza el perfil de la nueva compilación y ejecuta el publicador privado de AIMWALL. El publicador incrementa la revisión, firma el contenido con la clave privada protegida por Windows y reemplaza `catalog.json`. La clave privada nunca forma parte de este repositorio.

Los clientes vuelven a consultar el catálogo automáticamente al iniciar, al reintentar una actualización de perfil o al forzar la actualización desde el panel. Conservan la última revisión válida en caché si no hay conexión.
