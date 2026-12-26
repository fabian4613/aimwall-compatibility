"""Normaliza un volcado oficial para ConvertFrom-Json de Windows PowerShell.

rbxoffsets puede incluir claves que solo difieren en mayusculas (por ejemplo
Camera.Focus y Camera.focus). Windows PowerShell las considera duplicadas.
Este helper conserva la primera variante de cada clave sin distinguir
mayusculas y escribe JSON UTF-8 compacto. Solo se usa como respaldo cuando el
parseo directo falla; no modifica catalog-source.json ni catalog.json.
"""
import json
import sys


def normalize(value):
    if isinstance(value, dict):
        seen = set()
        result = {}
        for key, item in value.items():
            folded = key.casefold()
            if folded in seen:
                continue
            seen.add(folded)
            result[key] = normalize(item)
        return result
    if isinstance(value, list):
        return [normalize(item) for item in value]
    return value


def main():
    if len(sys.argv) != 3:
        raise SystemExit("uso: normalize-json.py entrada salida")
    with open(sys.argv[1], "r", encoding="utf-8-sig") as source:
        data = json.load(source)
    with open(sys.argv[2], "w", encoding="utf-8", newline="\n") as target:
        json.dump(normalize(data), target, ensure_ascii=False, separators=(",", ":"))


if __name__ == "__main__":
    main()
