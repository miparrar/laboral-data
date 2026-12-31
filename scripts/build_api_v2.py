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
from copy import deepcopy
from pathlib import Path

DIMENSIONS = ("indicator", "region", "sex", "age_group", "branch")
PERIOD = re.compile(r"^[0-9]{4}-(0[1-9]|1[0-2])$")
SEGMENT = re.compile(r"^[a-z0-9_+\-]+$")


# Los códigos territoriales son los ya utilizados por la API; las etiquetas
# son únicamente de presentación y no intervienen en la identidad.
REGION_LABELS = {
    "nacional": "Nacional", "arica_parinacota": "Arica y Parinacota",
    "tarapaca": "Tarapacá", "antofagasta": "Antofagasta", "atacama": "Atacama",
    "coquimbo": "Coquimbo", "valparaiso": "Valparaíso",
    "metropolitana": "Región Metropolitana", "ohiggins": "O’Higgins",
    "maule": "Maule", "nuble": "Ñuble", "biobio": "Biobío",
    "araucania": "La Araucanía", "los_rios": "Los Ríos", "los_lagos": "Los Lagos",
    "aysen": "Aysén", "magallanes": "Magallanes",
}
SEX_LABELS = {"total": "ambos sexos", "hombre": "hombres", "mujer": "mujeres"}
CODE = re.compile(r"^[a-z0-9_]+$")


def canonical_id(series):
    """Identidad semántica: nunca depende del archivo, tabulado u hoja."""
    parts = [series[key] for key in ("indicator", "region", "sex")]
    if not all(isinstance(part, str) and CODE.fullmatch(part) for part in parts):
        raise ValueError(f"Identificador inválido: {parts}")
    if series["region"] not in REGION_LABELS or series["sex"] not in SEX_LABELS:
        raise ValueError(f"Dimensión territorial o sexo desconocidos: {parts}")
    age = series.get("age_group")
    if age:
        if re.fullmatch(r"[0-9]+-[0-9]+", age):
            parts.append("edad_" + age.replace("-", "_"))
        elif re.fullmatch(r"[0-9]+\+", age):
            parts.append("edad_" + age[:-1] + "_mas")
        else:
            raise ValueError(f"Tramo etario no reconocido: {age}")
    branch = series.get("branch")
    if branch:
        if not isinstance(branch, str) or not CODE.fullmatch(branch):
            raise ValueError(f"Rama no reconocida: {branch}")
        parts.append("rama_" + branch)
    adjustment = series.get("adjustment", "original")
    if adjustment == "sa":
        parts.append("sa")
    elif adjustment != "original":
        raise ValueError(f"Ajuste no reconocido: {adjustment}")
    return ".".join(parts)


def merge_indicators(datasets):
    """Un concepto por indicador; integra capacidades de todos sus desgloses."""
    concepts = {}
    for dataset in datasets:
        for spec in dataset["indicators"]:
            key = spec["id"]
            if key not in concepts:
                concepts[key] = deepcopy(spec)
                continue
            concept = concepts[key]
            if spec["unit"] != concept["unit"]:
                raise ValueError(f"Unidades incompatibles para {key}")
            if spec.get("definition") and concept.get("definition") and (
                    spec["definition"] != concept["definition"]):
                raise ValueError(f"Definiciones incompatibles para {key}")
            if spec.get("definition") and not concept.get("definition"):
                concept["definition"] = spec["definition"]
            aliases = list(concept.get("aliases", [])) + list(spec.get("aliases", []))
            if spec["label"] != concept["label"]:
                aliases.append(spec["label"])
            if aliases:
                concept["aliases"] = list(dict.fromkeys(aliases))
            if spec.get("analysis"):
                analysis = concept.setdefault("analysis", deepcopy(spec["analysis"]))
                if analysis["measurement_type"] != spec["analysis"]["measurement_type"]:
                    raise ValueError(f"Medidas incompatibles para {key}")
                for field in ("allowed", "warnings"):
                    analysis[field] = list(dict.fromkeys(
                        analysis.get(field, []) + spec["analysis"].get(field, [])))
    return concepts


def series_label(series, indicator, branch_labels):
    details = [REGION_LABELS[series["region"]], SEX_LABELS[series["sex"]]]
    age = series.get("age_group")
    if age:
        details.append(age[:-1] + " años o más" if age.endswith("+")
                       else age.replace("-", "–") + " años")
    if series.get("branch"):
        details.append(branch_labels[series["branch"]])
    if series.get("adjustment") == "sa":
        details.append("desestacionalizada")
    return indicator["label"] + " — " + ", ".join(details)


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
    sources, index, result = [], [], {}
    total_observations = 0
    concepts = merge_indicators(catalog['datasets'])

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

        # El archivo de origen es una entidad separada del concepto estadístico.
        sources.append({
            "source_id": dataset_id, "title": dataset.get("title", dataset_id),
            "source": source["source"], "source_file": source["source_file"],
            "source_url": source["source_url"], "source_sha256": source["source_sha256"],
            **{k: dataset[k] for k in ("build_sha256", "parser_version") if k in dataset},
        })
        branch_labels = {b["id"]: b["label"] for b in
                         (dataset.get("dimension_labels") or {}).get("branch", [])}

        for series in dataset["series"]:
            source_key = series["series_key"]
            if identity(dataset_id, series) != source_key:
                raise ValueError(f"Dimensiones inconsistentes: {source_key}")
            series_id = canonical_id(series)
            rows = groups[source_key]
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
                raise ValueError(f"Identificador canónico duplicado: {series_id}")
            concept = concepts[series["indicator"]]
            if series["unit"] != concept["unit"]:
                raise ValueError(f"Unidad de serie incompatible: {series_id}")
            label = series_label(series, concept, branch_labels)
            result[path] = {
                "series_id": series_id, "label": label, "observations": observations,
            }
            index.append({
                "series_id": series_id, "label": label, "path": path,
                **{k: series[k] for k in DIMENSIONS if series.get(k) is not None},
                "unit": series["unit"], "frequency": source["frequency"],
                "adjustment": series.get("adjustment", "original"),
                "first_period": series["first_period"], "last_period": series["last_period"],
                "first_valid_period": series["first_valid_period"],
                "last_valid_period": series["last_valid_period"],
                "observations": series["observations"],
                "valid_observations": series["valid_observations"],
                "origin": {
                    "source_id": dataset_id, "sheet": series["source_sheet"],
                    "value_column": series["value_column"], "flag_column": series["note_column"],
                },
            })
            total_observations += len(observations)

    result["sources.json"] = {
        "schema_version": 1, "updated_at": catalog["updated_at"],
        "sources": sorted(sources, key=lambda item: item["source_id"]),
    }
    result["catalog.json"] = {
        "schema_version": 3,
        "updated_at": catalog["updated_at"],
        "period_definition": "central_month_of_rolling_quarter",
        "flags": {
            "a": "Estimación poco fiable según el INE",
            "b": "Estimación no fiable según el INE",
        },
        "flag_absent": "Sin nota de advertencia en la fuente; value=null indica ausencia de dato.",
        "series_count": len(index),
        "observation_count": total_observations,
        "sources_path": "sources.json",
        "analysis_note": "Las comparaciones requieren series con las dimensiones correspondientes.",
        "indicators": sorted(concepts.values(), key=lambda item: item["id"]),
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
    print(f"API v2: {len(outputs)-2} series; {len(changed)} archivos a modificar; "
          f"{len(stale)} obsoletos; {'validada' if check else 'generada'}.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--v1", type=Path, default=Path("api/v1"))
    parser.add_argument("--v2", type=Path, default=Path("api/v2"))
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    build(args.v1, args.v2, args.check)
