"""Pruebas del contrato compacto, sin red ni dependencias externas."""
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "build_api_v2", Path(__file__).resolve().parents[1] / "scripts/build_api_v2.py"
)
api = importlib.util.module_from_spec(spec)
spec.loader.exec_module(api)


class CompactAPI(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.v1 = Path(self.tmp.name) / "v1"
        self.v2 = Path(self.tmp.name) / "v2"
        (self.v1 / "series").mkdir(parents=True)
        self.id = "indicadores_principales_edad"
        self.key = self.id + "/tasa_desocupacion/nacional/total/65+"
        self.series_id = "tasa_desocupacion.nacional.total.edad_65_mas"
        self.meta = {
            "indicator": "tasa_desocupacion", "region": "nacional", "sex": "total",
            "age_group": "65+", "source_sheet": "65-Más", "unit": "percent",
        }
        self.shared = {
            "id": self.id, "source_file": "original.xlsx",
            "source_url": "https://www.ine.gob.cl/original.xlsx",
            "source_sha256": "a" * 64, "frequency": "rolling_quarter",
        }
        self.rows = [
            {**self.meta, "period": "2026-08", "value": 9.80675321234567,
             "quality_code": None, "quality": "sin_advertencia"},
            {**self.meta, "period": "2026-09", "value": 0,
             "quality_code": "b", "quality": "no_fiable"},
            {**self.meta, "period": "2026-10", "value": None,
             "quality_code": "a", "quality": "sin_dato"},
        ]
        self.series = {
            **self.meta, "series_key": self.key, "note_column": "C", "value_column": "D",
            "first_period": "2026-08", "last_period": "2026-10",
            "first_valid_period": "2026-08", "last_valid_period": "2026-09",
            "observations": 3, "valid_observations": 2,
        }

    def fixture(self):
        self.dataset = {
            **self.shared, "path": "series/" + self.id + ".json",
            "series": [self.series], "observations": len(self.rows),
            "indicators": [{"id": "tasa_desocupacion", "unit": "percent",
                            "label": "Tasa de desocupación"}],
        }
        source = {**self.shared, "source": "INE", "observations": self.rows}
        (self.v1 / self.dataset["path"]).write_text(json.dumps(source), encoding="utf-8")
        (self.v1 / "catalog.json").write_text(json.dumps({
            "updated_at": "2026-12-30T23:37:31Z", "datasets": [self.dataset],
        }), encoding="utf-8")

    def test_roundtrip_flags_precision_and_metadata(self):
        self.fixture()
        api.build(self.v1, self.v2)
        api.build(self.v1, self.v2, check=True)
        catalog = api.read_json(self.v2 / "catalog.json")
        self.assertEqual(catalog["series_count"], 1)
        self.assertEqual(catalog["observation_count"], 3)
        path = catalog["series"][0]["path"]
        self.assertEqual(path, "series/" + self.series_id + ".json")
        data = api.read_json(self.v2 / path)
        self.assertEqual(set(data), {"series_id", "label", "observations"})
        self.assertEqual(data["series_id"], self.series_id)
        self.assertEqual(data["label"], "Tasa de desocupación — Nacional, ambos sexos, 65 años o más")
        self.assertEqual(catalog["series"][0]["age_group"], "65+")
        self.assertEqual(catalog["series"][0]["origin"], {
            "source_id": self.id, "sheet": "65-Más",
            "value_column": "D", "flag_column": "C",
        })
        sources = api.read_json(self.v2 / catalog["sources_path"])
        self.assertEqual(sources["sources"][0]["source_sha256"], "a" * 64)
        self.assertNotIn("datasets", catalog)
        self.assertEqual(data["observations"], [
            {"period": "2026-08", "value": 9.80675321234567},
            {"period": "2026-09", "value": 0, "flag": "b"},
            {"period": "2026-10", "value": None, "flag": "a"},
        ])
        for old, new in zip(self.rows, data["observations"]):
            self.assertEqual(old["period"], new["period"])
            self.assertEqual(old["value"], new["value"])
            self.assertEqual(old["quality_code"], new.get("flag"))

    def test_missing_value_without_flag(self):
        row = {**self.rows[2], "quality_code": None}
        self.assertEqual(api.observation(row), {"period": "2026-10", "value": None})

    def test_duplicate_period_rejected(self):
        self.rows[1]["period"] = self.rows[0]["period"]
        self.fixture()
        with self.assertRaisesRegex(ValueError, "Cobertura"):
            api.build(self.v1, self.v2)
        self.assertFalse((self.v2 / "catalog.json").exists())

    def test_inventory_mismatch_rejected(self):
        self.series["series_key"] = self.key + "/otra"
        self.fixture()
        with self.assertRaisesRegex(ValueError, "Inventario"):
            api.build(self.v1, self.v2)

    def test_unknown_flag_rejected(self):
        self.rows[0]["quality_code"] = "x"
        self.fixture()
        with self.assertRaisesRegex(ValueError, "Flag desconocido"):
            api.build(self.v1, self.v2)

    def test_check_detects_changes_and_removes_only_stale_series(self):
        self.fixture()
        api.build(self.v1, self.v2)
        path = self.v2 / "series" / self.key
        stale = path.with_name("stale.json")
        stale.parent.mkdir(parents=True, exist_ok=True)
        stale.write_text("{}", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "desactualizada"):
            api.build(self.v1, self.v2, check=True)
        api.build(self.v1, self.v2)
        self.assertFalse(stale.exists())
        api.build(self.v1, self.v2, check=True)

    def test_canonical_names(self):
        cases = [
            ({}, "tasa_desocupacion.nacional.total"),
            ({"sex": "hombre"}, "tasa_desocupacion.nacional.hombre"),
            ({"region": "metropolitana"}, "tasa_desocupacion.metropolitana.total"),
            ({"age_group": "15-24"}, "tasa_desocupacion.nacional.total.edad_15_24"),
            ({"indicator": "ocupados", "branch": "construccion"},
             "ocupados.nacional.total.rama_construccion"),
            ({"adjustment": "sa"}, "tasa_desocupacion.nacional.total.sa"),
        ]
        base = {"indicator": "tasa_desocupacion", "region": "nacional", "sex": "total"}
        for dims, expected in cases:
            self.assertEqual(api.canonical_id({**base, **dims}), expected)
        self.assertEqual(api.canonical_id({**base, "dataset": "otro", "source_sheet": "AS"}),
                         cases[0][1])

    def test_source_move_does_not_change_series_id(self):
        self.fixture()
        before = api.payloads(self.v1)
        old_id = self.id
        self.id = "tabulado_nuevo"
        self.key = self.key.replace(old_id, self.id)
        self.series["series_key"] = self.key
        self.shared["id"] = self.id
        self.fixture()
        after = api.payloads(self.v1)
        path = "series/" + self.series_id + ".json"
        self.assertEqual(before[path], after[path])
        self.assertEqual(after["catalog.json"]["series"][0]["origin"]["source_id"], self.id)

    def test_duplicate_canonical_id_rejected_across_sources(self):
        self.fixture()
        catalog = api.read_json(self.v1 / "catalog.json")
        duplicate = json.loads(json.dumps(catalog["datasets"][0]))
        new_id = "otro_tabulado"
        duplicate["id"] = new_id
        duplicate["path"] = "series/" + new_id + ".json"
        duplicate["series"][0]["series_key"] = self.key.replace(self.id, new_id)
        data = api.read_json(self.v1 / self.dataset["path"])
        data["id"] = new_id
        (self.v1 / duplicate["path"]).write_text(json.dumps(data), encoding="utf-8")
        catalog["datasets"].append(duplicate)
        (self.v1 / "catalog.json").write_text(json.dumps(catalog), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "Identificador canónico duplicado"):
            api.build(self.v1, self.v2)

    def test_dimension_mismatch_rejected(self):
        self.rows[0]["source_sheet"] = "H"
        self.fixture()
        with self.assertRaisesRegex(ValueError, "Metadata repetida"):
            api.build(self.v1, self.v2)


if __name__ == "__main__":
    unittest.main()
