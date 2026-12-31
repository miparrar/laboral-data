#!/usr/bin/env bash
set -euo pipefail
dir=docs/presentaciones/2026
mkdir -p "$dir"
base='https://www.ine.gob.cl/docs/default-source/ocupacion-y-desocupacion/publicaciones-y-anuarios/presentaciones-de-resultados/2026'
for month in $(seq -w 1 10); do
  name="resultados_ene_2026_${month}.pdf"
  url="$base/$name"
  if [[ "$month" == 10 ]]; then url="$url?sfvrsn=5dd9a0d7_8"; fi
  tmp=$(mktemp)
  curl --fail --location --retry 3 --max-time 120 "$url" -o "$tmp"
  if [[ "$(head -c 5 "$tmp")" != '%PDF-' ]]; then
    rm -f "$tmp"
    echo "Respuesta no PDF: $url" >&2
    exit 1
  fi
  mv "$tmp" "$dir/$name"
done
