"""Execute the actual dbt SQL against local DuckDB fixtures, without AWS access."""

from __future__ import annotations

import copy
import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any

import duckdb

ROOT = Path(__file__).resolve().parents[1]
SCHEMAS = {
    "iowrt": (
        "series varchar, date varchar, sales double, volume double, "
        "volume_sa double, snapshot_id varchar"
    ),
    "iowrt_3d": (
        "series varchar, date varchar, group_code varchar, sales double, "
        "volume double, snapshot_id varchar"
    ),
    "fuelprice": (
        "series_type varchar, date varchar, ron95 double, ron97 double, "
        "diesel double, snapshot_id varchar"
    ),
    "msic": "group_code varchar, desc_en varchar, snapshot_id varchar",
}


def seed_database(path: Path, data: dict[str, list[dict[str, Any]]]) -> None:
    with duckdb.connect(str(path)) as connection:
        connection.execute("create schema raw")
        for table, definition in SCHEMAS.items():
            connection.execute(f"create table raw.{table} ({definition})")
            columns = [field.split()[0] for field in definition.split(", ")]
            if data[table]:
                placeholders = ", ".join("?" for _ in columns)
                connection.executemany(
                    f"insert into raw.{table} values ({placeholders})",
                    [[row[column] for column in columns] for row in data[table]],
                )


def build(path: Path, artifacts: Path) -> subprocess.CompletedProcess[str]:
    executable = shutil.which("dbt")
    if executable is None:
        raise RuntimeError("dbt is missing; install the project's development dependencies")
    environment = {
        **os.environ,
        "DBT_DUCKDB_PATH": str(path),
        "RAW_DATABASE": "raw",
        "CANDIDATE_DATABASE": "candidate",
        "DBT_SEND_ANONYMOUS_USAGE_STATS": "false",
        "DBT_LOG_PATH": str(artifacts / "logs"),
    }
    return subprocess.run(
        [
            executable,
            "build",
            "--project-dir",
            str(ROOT / "dbt"),
            "--profiles-dir",
            str(ROOT / "dbt"),
            "--target",
            "duckdb",
            "--target-path",
            str(artifacts / "target"),
            "--vars",
            json.dumps({"run_date": "2020-02-10"}),
        ],
        env=environment,
        capture_output=True,
        text=True,
        timeout=180,
        check=False,
    )


def main() -> None:
    fixture = json.loads((ROOT / "dbt/fixtures/normal.json").read_text())
    with tempfile.TemporaryDirectory(prefix="retail-dbt-") as directory:
        root = Path(directory)
        normal = root / "normal.duckdb"
        seed_database(normal, fixture)
        first = build(normal, root / "normal")
        if first.returncode:
            raise AssertionError(first.stdout + first.stderr)
        with duckdb.connect(str(normal)) as connection:
            observed = connection.execute(
                "select cast(ymd_date as varchar), group_code, sales, ron95, ron97, diesel, "
                "fuel_observation_count from candidate.mart_retail_fuel_monthly order by group_code"
            ).fetchall()
        expected = [
            ("2020-01-01", "451", 50.0, 6.0, 7.0, 3.0, 5),
            ("2020-01-01", "ALL", 100.0, 6.0, 7.0, 3.0, 5),
        ]
        assert observed == expected, (observed, expected)
        second = build(normal, root / "repeat")
        if second.returncode:
            raise AssertionError(second.stdout + second.stderr)
        with duckdb.connect(str(normal)) as connection:
            repeated = connection.execute(
                "select cast(ymd_date as varchar), group_code, sales, ron95, ron97, diesel, "
                "fuel_observation_count from candidate.mart_retail_fuel_monthly order by group_code"
            ).fetchall()
        assert repeated == expected, repeated
        print("PASS monthly values, snapshot selection, level filtering, incomplete month, repeat")

        cases = {}
        missing = copy.deepcopy(fixture)
        missing["fuelprice"] = [row for row in missing["fuelprice"] if row["date"] != "2020-01-16"]
        cases["missing_week"] = missing
        missing_boundary = copy.deepcopy(fixture)
        missing_boundary["fuelprice"] = [
            row for row in missing_boundary["fuelprice"] if row["date"] != "2019-12-26"
        ]
        cases["missing_month_boundary"] = missing_boundary
        missing_tail = copy.deepcopy(fixture)
        missing_tail["fuelprice"] = [
            row for row in missing_tail["fuelprice"] if row["date"] != "2020-02-06"
        ]
        cases["missing_tail"] = missing_tail
        missing_month = copy.deepcopy(fixture)
        missing_month["fuelprice"] = []
        cases["missing_fuel_month"] = missing_month
        orphan = copy.deepcopy(fixture)
        orphan["iowrt_3d"][0]["group_code"] = "999"
        cases["orphan_group"] = orphan
        duplicate = copy.deepcopy(fixture)
        duplicate["iowrt_3d"].append(copy.deepcopy(duplicate["iowrt_3d"][0]))
        cases["duplicate_retail"] = duplicate
        duplicate_fuel = copy.deepcopy(fixture)
        duplicate_fuel["fuelprice"].append(copy.deepcopy(duplicate_fuel["fuelprice"][1]))
        cases["duplicate_fuel"] = duplicate_fuel
        missing_retail = copy.deepcopy(fixture)
        missing_retail["iowrt_3d"] = []
        cases["missing_group_source"] = missing_retail
        for name, data in cases.items():
            path = root / f"{name}.duckdb"
            seed_database(path, data)
            result = build(path, root / name)
            if result.returncode == 0:
                raise AssertionError(f"{name} unexpectedly passed")
            if not (root / name / "target/run_results.json").exists():
                raise AssertionError(
                    f"{name} failed before running tests:\n{result.stdout}\n{result.stderr}"
                )
            results = json.loads((root / name / "target/run_results.json").read_text())
            if not any(entry["status"] == "fail" for entry in results["results"]):
                raise AssertionError(f"{name} failed without a data-test failure:\n{result.stdout}")
            print(f"PASS rejects {name}")


if __name__ == "__main__":
    main()
