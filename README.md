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

## Versiones incluidas al 26/12/2026

La **revisión 2** del catálogo firmado incluye las cinco compilaciones más recientes de Roblox. El ejecutable de AIMWALL además las lleva incorporadas para funcionar sin conexión.

| Compilación de Roblox | Identificador | `VisualEngine/Pointer` |
| --- | --- | --- |
| 0.751.0.7511605 | `version-52ce6b53b208434f` | `149452920` (`0x8E87878`) |
| 0.751.0.7511602 | `version-c1f9d027352b4852` | `149452920` (`0x8E87878`) |
| 0.751.0.7511594 | `version-43c2aca1168645f1` | `149452664` (`0x8E87778`) |
| 0.751.0.7511591 | `version-dd5930ab197f4590` | `149453048` (`0x8E878F8`) |
| 0.751.0.7511587 | `version-219ebb0408944973` | `149453048` (`0x8E878F8`) |

Campos internos comunes confirmados para esas compilaciones: `VisualEngine/ViewMatrix=432`, `DataModel/Workspace=360`, `Humanoid/Health=388`, `Player/ModelInstance=720`, `Player/UserId=184` y `Player/Team=784`. La entrada de `52ce…` incluye además `PrimitiveFlags/Anchored=1`.

Estos son los únicos datos que el catálogo puede aportar cuando el volcado oficial de rbxoffsets los omite o los publica en cero. El resto de los offsets proviene siempre del volcado oficial de la compilación exacta.

## Publicar una revisión

El operador edita `catalog-source.json` en su copia local, agrega o actualiza el perfil de la nueva compilación y ejecuta el publicador privado de AIMWALL. El publicador incrementa la revisión, firma el contenido con la clave privada protegida por Windows y reemplaza `catalog.json`. La clave privada nunca forma parte de este repositorio.

Los clientes vuelven a consultar el catálogo automáticamente al iniciar, al reintentar una actualización de perfil o al forzar la actualización desde el panel. Conservan la última revisión válida en caché si no hay conexión.
