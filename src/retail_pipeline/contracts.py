"""Parse external CSV at the boundary using versioned contracts."""

import csv
import io
import math
import re
from datetime import date
from pathlib import Path
from typing import Any

import yaml

Row = dict[str, Any]


class QualityError(ValueError):
    """Input cannot be published under the data contract."""


def load_contract(path: str | Path) -> dict[str, Any]:
    with Path(path).open() as stream:
        return dict(yaml.safe_load(stream))


def normalize(payload: bytes, name: str, contract: dict[str, Any], run_date: date) -> list[Row]:
    spec = contract["datasets"][name]
    reader = csv.DictReader(io.StringIO(payload.decode("utf-8-sig")))
    renames = spec.get("rename", {})
    required = set(spec["columns"])
    header = {renames.get(c, c) for c in reader.fieldnames or []}
    if not required <= header or not set(spec.get("select", {})) <= set(reader.fieldnames or []):
        raise QualityError(f"{name}: missing contract columns")
    rows: list[Row] = []
    keys: set[tuple[Any, ...]] = set()
    for source in reader:
        if any(source.get(k) != str(v) for k, v in spec.get("select", {}).items()):
            continue
        renamed = {renames.get(k, k): v for k, v in source.items()}
        row: Row = {}
        for column, kind in spec["columns"].items():
            value = renamed.get(column)
            if value is None or value == "":
                if kind.startswith("nullable_"):
                    row[column] = None
                    continue
                raise QualityError(f"{name}: null {column}")
            try:
                if kind == "date":
                    parsed = date.fromisoformat(value)
                    if parsed > run_date:
                        raise ValueError("future date")
                    if name.startswith("iowrt") and parsed.day != 1:
                        raise ValueError("monthly date must be first day")
                    row[column] = parsed.isoformat()
                elif kind.endswith("number"):
                    number = float(value)
                    if not math.isfinite(number) or number < 0:
                        raise ValueError("expected finite nonnegative level")
                    row[column] = number
                elif kind == "code3":
                    if not re.fullmatch(r"\d{3}", value):
                        raise ValueError("expected three-digit code")
                    row[column] = value
                else:
                    row[column] = value
            except (ValueError, TypeError) as error:
                raise QualityError(f"{name}: invalid {column}: {value!r}") from error
        key = tuple(row[c] for c in spec["primary_key"])
        if key in keys:
            raise QualityError(f"{name}: duplicate key {key}")
        keys.add(key)
        rows.append(row)
    if not rows:
        raise QualityError(f"{name}: no selected rows")
    if "max_age_days" in spec:
        newest = max(date.fromisoformat(row["date"]) for row in rows)
        if (run_date - newest).days > spec["max_age_days"]:
            raise QualityError(f"{name}: stale source at {newest}")
    return sorted(rows, key=lambda row: tuple(str(row[c]) for c in spec["primary_key"]))


def validate_references(datasets: dict[str, list[Row]]) -> None:
    groups = {row["group_code"] for row in datasets["msic"]}
    missing = {row["group_code"] for row in datasets["iowrt_3d"]} - groups
    if missing:
        raise QualityError(f"iowrt_3d: unknown MSIC groups {sorted(missing)}")
