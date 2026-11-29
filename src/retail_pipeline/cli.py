"""Run an offline fixture pipeline with immutable inputs and atomic publication."""

import argparse
import fcntl
import json
import os
import tempfile
from datetime import date
from pathlib import Path

import pyarrow.parquet as pq

from retail_pipeline.contracts import QualityError, load_contract, normalize, validate_references
from retail_pipeline.monthly import build_mart, check_publication
from retail_pipeline.storage import digest, json_bytes, parquet_bytes


def run_local(fixtures: Path, output: Path, run_date: date, contract_path: Path) -> Path:
    contract = load_contract(contract_path)
    output.mkdir(parents=True, exist_ok=True)
    with (output / ".lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        manifest_path = output / "manifests" / f"{run_date}.json"
        manifest_path.parent.mkdir(exist_ok=True)
        public = output / "published.json"
        previous_meta = json.loads(public.read_text()) if public.exists() else None
        if previous_meta and previous_meta["run_date"] > str(run_date):
            raise QualityError("cannot publish an older run_date")
        datasets = {}
        snapshots = {}
        for name in contract["datasets"]:
            if manifest_path.exists():
                snapshots = json.loads(manifest_path.read_text())["snapshots"]
                datasets[name] = pq.read_table(output / snapshots[name]).to_pylist()
                continue
            payload = (fixtures / f"{name}.csv").read_bytes()
            try:
                datasets[name] = normalize(payload, name, contract, run_date)
            except QualityError as error:
                quarantine = output / "quarantine" / name / digest(payload)
                quarantine.mkdir(parents=True, exist_ok=True)
                (quarantine / "input.csv").write_bytes(payload)
                (quarantine / "reason.json").write_bytes(json_bytes({"error": str(error)}))
                raise
            key = f"raw/{name}/{digest(payload)}.parquet"
            target = output / key
            target.parent.mkdir(parents=True, exist_ok=True)
            if not target.exists():
                target.write_bytes(parquet_bytes(datasets[name]))
            snapshots[name] = key
        validate_references(datasets)
        if not manifest_path.exists():
            manifest_path.write_bytes(
                json_bytes({"run_date": str(run_date), "snapshots": snapshots})
            )
        candidate = build_mart(datasets, run_date, contract)
        previous = (
            pq.read_table(output / previous_meta["path"]).to_pylist() if previous_meta else []
        )
        check_publication(candidate, previous, contract["analysis"]["maximum_row_change_fraction"])
        content = parquet_bytes(candidate)
        key = f"candidates/{digest(content)}.parquet"
        target = output / key
        target.parent.mkdir(exist_ok=True)
        if not target.exists():
            target.write_bytes(content)
        with tempfile.NamedTemporaryFile(dir=output, delete=False) as temp:
            temp.write(json_bytes({"run_date": str(run_date), "path": key}))
            temporary = temp.name
        os.replace(temporary, public)
        (output / "quality.json").write_bytes(
            json_bytes({"status": "passed", "rows": len(candidate)})
        )
        return target


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixtures", type=Path, default=Path("tests/fixtures"))
    parser.add_argument("--output", type=Path, default=Path("artifacts/local"))
    parser.add_argument("--run-date", type=date.fromisoformat, default=date(2024, 3, 1))
    parser.add_argument("--contract", type=Path, default=Path("contracts/datasets.yaml"))
    args = parser.parse_args()
    print(run_local(args.fixtures, args.output, args.run_date, args.contract))


if __name__ == "__main__":
    main()
