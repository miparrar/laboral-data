#!/usr/bin/env python3
"""Publica historias compactas por serie a partir de la API v1 validada.

Sin nuevas descargas ni dependencias externas. La API v1 es la entrada
reproducible; la metadata del catálogo determina cada serie y su procedencia.
"""
import argparse
import json
import math
import re
from collections import defaultdict
from pathlib import Path

DIMENSIONS = ("indicator", "region", "sex", "age_group", "branch")
PERIOD = re.compile(r"^[0-9]{4}-(0[1-9]|1[0-2])$")
SEGMENT = re.compile(r"^[a-z0-9_+\-]+$")


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


def encode(payload):
    # Cabecera legible; una observación por línea para diffs pequeños en Git.
    if isinstance(payload.get("observations"), list):
        header = {k: v for k, v in payload.items() if k != "observations"}
        top = json.dumps(header, ensure_ascii=False, allow_nan=False, indent=2)
        rows = ",\n".join(
            "    " + json.dumps(row, ensure_ascii=False, allow_nan=False,
                                 separators=(",", ":"))
            for row in payload["observations"]
        )
        text = top[:-2] + ',\n  "observations": [\n' + rows + "\n  ]\n}\n"
    else:
        text = json.dumps(payload, ensure_ascii=False, allow_nan=False, indent=2) + "\n"
    return text.encode("utf-8")


def identity(dataset_id, row):
    parts = [dataset_id] + [row[k] for k in DIMENSIONS if row.get(k) is not None]
    if not all(isinstance(part, str) and SEGMENT.fullmatch(part) for part in parts):
        raise ValueError(f"Clave estadística inválida: {parts}")
    return "/".join(parts)


def observation(row):
    period, value, flag = row["period"], row["value"], row.get("quality_code")
    if not isinstance(period, str) or not PERIOD.fullmatch(period):
        raise ValueError(f"Período inválido: {period}")
    if value is not None and (type(value) not in (int, float) or not math.isfinite(value)):
        raise ValueError(f"Valor no numérico: {value}")
    if flag not in (None, "", "a", "b"):
        raise ValueError(f"Flag desconocido: {flag}")
    expected_quality = ("sin_dato" if value is None else
                        {"a": "poco_fiable", "b": "no_fiable"}.get(flag, "sin_advertencia"))
    if row.get("quality") != expected_quality:
        raise ValueError(f"Calidad y flag inconsistentes en {period}")
    result = {"period": period, "value": value}
    if flag:
        result["flag"] = flag
    return result


def payloads(v1):
    """Genera el catálogo y una historia por clave estadística; valida cobertura."""
    catalog = read_json(v1 / "catalog.json")
    datasets, index, result = [], [], {}
    total_observations = 0

    for dataset in catalog["datasets"]:
        dataset_id = dataset["id"]
        source = read_json(v1 / dataset["path"])
        if source["id"] != dataset_id:
            raise ValueError(f"Tabulado inconsistente: {dataset_id}")
        for key in ("frequency", "source_file", "source_url", "source_sha256"):
            if source[key] != dataset[key]:
                raise ValueError(f"Metadata de fuente inconsistente: {dataset_id}/{key}")

        groups = defaultdict(list)
        for row in source["observations"]:
            groups[identity(dataset_id, row)].append(row)
        expected = [s["series_key"] for s in dataset["series"]]
        if len(set(expected)) != len(expected) or set(groups) != set(expected):
            raise ValueError(f"Inventario de series inconsistente: {dataset_id}")
        if len(source["observations"]) != dataset["observations"]:
            raise ValueError(f"Cantidad de observaciones inconsistente: {dataset_id}")

        # Las definiciones y procedencia compartida se conservan por tabulado.
        metadata = {k: v for k, v in dataset.items()
                    if k not in ("path", "series", "quality_codes")}
        metadata["source"] = source["source"]
        datasets.append(metadata)

        for series in dataset["series"]:
            series_id = series["series_key"]
            if identity(dataset_id, series) != series_id:
                raise ValueError(f"Dimensiones inconsistentes: {series_id}")
            rows = groups[series_id]
            for row in rows:
                for key in (*DIMENSIONS, "unit", "source_sheet"):
                    if row.get(key) != series.get(key):
                        raise ValueError(f"Metadata repetida inconsistente: {series_id}/{key}")
            rows = sorted(rows, key=lambda row: row["period"])
            observations = [observation(row) for row in rows]
            periods = [o["period"] for o in observations]
            valid = [o["period"] for o in observations if o["value"] is not None]
            if (len(set(periods)) != len(periods) or
                    len(periods) != series["observations"] or
                    periods[0] != series["first_period"] or periods[-1] != series["last_period"] or
                    len(valid) != series["valid_observations"] or
                    (valid[0] if valid else None) != series["first_valid_period"] or
                    (valid[-1] if valid else None) != series["last_valid_period"]):
                raise ValueError(f"Cobertura o períodos inconsistentes: {series_id}")

            path = "series/" + series_id + ".json"
            if path in result:
                raise ValueError(f"Ruta de serie duplicada: {path}")
            header = {"schema_version": 2, "series_id": series_id, "dataset": dataset_id}
            header.update({k: series[k] for k in DIMENSIONS if series.get(k) is not None})
            header.update({
                "unit": series["unit"], "frequency": source["frequency"],
                "source": source["source"], "source_file": source["source_file"],
                "source_url": source["source_url"], "source_sha256": source["source_sha256"],
                "source_sheet": series["source_sheet"],
                "note_column": series["note_column"], "value_column": series["value_column"],
            })
            result[path] = {**header, "observations": observations}
            index.append({
                "series_id": series_id, "dataset": dataset_id, "path": path,
                **{k: v for k, v in series.items() if k != "series_key"}
            })
            total_observations += len(observations)

    result["catalog.json"] = {
        "schema_version": 2,
        "updated_at": catalog["updated_at"],
        "period_definition": "central_month_of_rolling_quarter",
        "flags": {
            "a": "Estimación poco fiable según el INE",
            "b": "Estimación no fiable según el INE",
        },
        "flag_absent": "Sin nota de advertencia en la fuente; value=null indica ausencia de dato.",
        "series_count": len(index),
        "observation_count": total_observations,
        "datasets": datasets,
        "series": sorted(index, key=lambda s: s["series_id"]),
    }
    return result


def build(v1=Path("api/v1"), v2=Path("api/v2"), check=False):
    # Generar y validar en memoria antes de modificar los archivos.
    outputs = {path: encode(data) for path, data in payloads(v1).items()}
    managed = {p.relative_to(v2).as_posix() for p in (v2 / "series").rglob("*.json")}
    stale = managed - outputs.keys()
    changed = [path for path, body in outputs.items()
               if not (v2 / path).is_file() or (v2 / path).read_bytes() != body]
    if check:
        if changed or stale:
            raise ValueError(f"API v2 desactualizada: {len(changed)} cambios, {len(stale)} obsoletos")
    else:
        for path in changed:
            target = v2 / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(outputs[path])
        for path in sorted(stale):
            (v2 / path).unlink()
    print(f"API v2: {len(outputs)-1} series; {len(changed)} archivos a modificar; "
          f"{len(stale)} obsoletos; {'validada' if check else 'generada'}.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--v1", type=Path, default=Path("api/v1"))
    parser.add_argument("--v2", type=Path, default=Path("api/v2"))
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    build(args.v1, args.v2, args.check)
