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

## Versiones incluidas (revisión 6, 01/01/2027)

La **revisión 6** del catálogo firmado incluye las seis compilaciones más recientes de Roblox. El ejecutable de AIMWALL además las lleva incorporadas para funcionar sin conexión.

| Compilación de Roblox | Identificador | `VisualEngine/Pointer` |
| --- | --- | --- |
| 0.751.0.7511608 | `version-dad5a61e875c45b3` | `149461240` (`0x8E898F8`) |
| 0.751.0.7511605 | `version-52ce6b53b208434f` | `149452920` (`0x8E87878`) |
| 0.751.0.7511602 | `version-c1f9d027352b4852` | `149452920` (`0x8E87878`) |
| 0.751.0.7511594 | `version-43c2aca1168645f1` | `149452664` (`0x8E87778`) |
| 0.751.0.7511591 | `version-dd5930ab197f4590` | `149453048` (`0x8E878F8`) |
| 0.751.0.7511587 | `version-219ebb0408944973` | `149453048` (`0x8E878F8`) |

Campos internos comunes confirmados para esas compilaciones: `VisualEngine/ViewMatrix=432`, `DataModel/Workspace=360`, `Humanoid/Health=388`, `Player/ModelInstance=720`, `Player/UserId=184` y `Player/Team=784`. La entrada de `52ce…` incluye además `PrimitiveFlags/Anchored=1`.

Para `52ce…` y `dad5…` el catálogo aporta también los campos internos que necesita la calibración local de Vuelo/Speed y que el volcado oficial no publica: `Humanoid/FloorMaterial=376`, `Humanoid/HumanoidState=2216`, `Humanoid/HumanoidStateID=32`, `Humanoid/Walkspeed=456`, `Humanoid/HumanoidRootPart=1472`, `Humanoid/SeatPart=240`, `Model/PrimaryPart=600`, `Primitive/Flags=446`, `Primitive/AssemblyLinearVelocity=224` y `PrimitiveFlags/Anchored`. En `52ce…` `Anchored=1`; en `dad5…` es `32`, medido en vivo: los personajes que se mueven tienen bytes de flags 217/220/222 y el único bit que permanece en 0 es el bit 5. Las máscaras 1 (getvexor/dems/justvalkz) y 2 (RbxDumperV3) bloqueaban personajes activos. El `HumanoidRootPart=1472` proviene de la medición en vivo de `52ce…`; getvexor/RbxDumperV3 informaban 1120 para ese campo.

Estos son los únicos datos que el catálogo puede aportar cuando el volcado oficial de rbxoffsets los omite o los publica en cero. El resto de los offsets proviene siempre del volcado oficial de la compilación exacta.

## Publicar una revisión

El operador edita `catalog-source.json` en su copia local, agrega o actualiza el perfil de la nueva compilación y ejecuta el publicador privado de AIMWALL. El publicador incrementa la revisión, firma el contenido con la clave privada protegida por Windows y reemplaza `catalog.json`. La clave privada nunca forma parte de este repositorio.

Los clientes vuelven a consultar el catálogo automáticamente al iniciar, al reintentar una actualización de perfil o al forzar la actualización desde el panel. Conservan la última revisión válida en caché si no hay conexión.

## Automatización en GitHub Actions

El workflow [`.github/workflows/update-catalog.yml`](.github/workflows/update-catalog.yml) se ejecuta cada 10 minutos y también puede lanzarse manualmente desde la pestaña **Actions**.

1. Consulta el índice de rbxoffsets y detecta identificadores nuevos.
2. Descarga el volcado oficial de cada uno. Si ya trae todos los campos obligatorios, no necesita complemento.
3. Si faltan campos internos, consulta fuentes públicas independientes para esa compilación exacta y contrasta los valores. Nunca infiere offsets de otra build. Las fuentes son `getvexor`, `heliynn`, `dems`, `RbxDumperV3` (`ujjal-saha/RbxDumperV3`) y `JustValkz/Offsets` (Valkz Dumper). `getvexor` es la fuente primaria y completa: si es la única que publica un campo, su valor se acepta como fuente única y queda registrado en el resumen. Si dos o más fuentes publican un campo, se exige una mayoría estricta; si empatan o no coinciden, no se publica. Se descarta el valor de `dems` para `Humanoid/Health` cuando coincide con el `HealthDisplayDistance` publicado por otra fuente y alguna fuente publica un `Health` distinto (error de etiquetado detectado en 0.751.0.7511608). Para los campos de movimiento, si todas las fuentes que publican el campo en la build nueva y en la línea base verificada coinciden en que el valor no cambió, se conserva el valor verificado de la línea base; si cambió, solo se acepta con acuerdo de dos o más fuentes. Si no hay acuerdo, el campo se omite: el perfil de lectura se publica igual y Vuelo/Speed quedan deshabilitados hasta verificarlos.
4. Si todos los campos obligatorios quedan confirmados, actualiza `catalog-source.json`, incrementa la revisión, firma `catalog.json` con RSA-SHA256 y hace commit/push como `github-actions[bot]`.
5. Si todavía no hay consenso, no modifica el catálogo: deja el detalle en el resumen de la ejecución y reintenta en la próxima vuelta.

El pipeline detecta builds nuevas contra el **catálogo firmado**, no contra `catalog-source.json`. Antes de publicar exige que `catalog-source.json` coincida con el catálogo firmado en los perfiles ya publicados y que no queden perfiles pendientes de firma sin resolver; si algo no cuadra, falla sin modificar nada. Así un perfil agregado a mano sin firmar no se saltea ni se firma sin consenso.

La clave privada se guarda como secreto cifrado `CATALOG_PRIVATE_KEY` del repositorio y solo se expone al workflow programado/manual de la rama principal. El script público de automatización es `tools/Update-Catalog.ps1`; `tools/normalize-json.py` solo normaliza claves duplicadas por mayúsculas/minúsculas del volcado oficial. Ninguno de estos archivos contiene la clave privada ni código fuente de AIMWALL.

El flujo manual (`manual_publish=true`) firma `catalog-source.json` tal cual, pero antes ejecuta `Update-Catalog.ps1 -ValidateSourceOnly`: valida estructura, campos obligatorios y que cada perfil nuevo o modificado coincida con el consenso de fuentes. Si algo no coincide, no se firma ni se publica. Así se evita, por ejemplo, publicar un `VisualEngine/Pointer` copiado de otra compilación.

También se puede lanzar el workflow con `probe_version=<identificador>` para ejecutar solo un DryRun de esa build y ver el detalle de fuentes y consenso, sin firmar ni publicar.

## Fuentes consultadas

- `getvexor`: `https://getvexor.fyi/<version>/offsets.json`
- `heliynn`: `guest-king/heliynn.github.io` (volcado por build o predump)
- `dems`: `svanidzedeme57-max/dems-offsets` (`versions/<version>/bundle.json`)
- `RbxDumperV3`: `ujjal-saha/RbxDumperV3` (`<version>/Offsets.json`)
- `JustValkz/Offsets`: `JustValkz/Offsets` (`<version>/offsets.json`)
