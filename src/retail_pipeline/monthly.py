"""Deterministic local reference implementation of the monthly mart."""

import calendar
from datetime import date, timedelta
from typing import Any

from retail_pipeline.contracts import QualityError, Row, validate_references


def build_mart(
    datasets: dict[str, list[Row]], run_date: date, contract: dict[str, Any]
) -> list[Row]:
    validate_references(datasets)
    policy = contract["analysis"]
    first = date.fromisoformat(policy["start_date"])
    cutoff = run_date.replace(day=1)
    fuel = sorted(datasets["fuelprice"], key=lambda row: row["date"])
    descriptions = {row["group_code"]: row["desc_en"] for row in datasets["msic"]}
    retail = [dict(row, group_code="ALL") for row in datasets["iowrt"]]
    retail += datasets["iowrt_3d"]
    output: list[Row] = []
    for row in retail:
        month = date.fromisoformat(row["date"])
        if not first <= month < cutoff:
            continue
        next_month = month + timedelta(days=calendar.monthrange(month.year, month.month)[1])
        observations = [x for x in fuel if month <= date.fromisoformat(x["date"]) < next_month]
        previous = [x for x in fuel if date.fromisoformat(x["date"]) <= month]
        following = [x for x in fuel if date.fromisoformat(x["date"]) >= next_month]
        if not observations or not previous or not following:
            raise QualityError(f"fuelprice: incomplete month {month}")
        coverage = [
            previous[-1],
            *[x for x in fuel if month < date.fromisoformat(x["date"]) < next_month],
            following[0],
        ]
        gaps = [
            (date.fromisoformat(b["date"]) - date.fromisoformat(a["date"])).days
            for a, b in zip(coverage, coverage[1:], strict=False)
        ]
        if max(gaps, default=0) > policy["max_gap_days"]:
            raise QualityError(f"fuelprice: missing week in {month}")
        result = {
            "ymd_date": row["date"],
            "group_code": row["group_code"],
            "group_name": descriptions.get(row["group_code"], "All wholesale and retail trade"),
            "sales": row["sales"],
            "volume": row["volume"],
        }
        for column in policy["fuel_columns"]:
            result[column] = sum(x[column] for x in observations) / len(observations)
        output.append(result)
    if not output:
        raise QualityError("mart: no complete retail months")
    return sorted(output, key=lambda row: (row["ymd_date"], row["group_code"]))


def check_publication(candidate: list[Row], previous: list[Row], threshold: float) -> None:
    if previous and abs(len(candidate) - len(previous)) / len(previous) > threshold:
        raise QualityError("mart: row count changed beyond contract threshold")
    if previous and max(x["ymd_date"] for x in candidate) < max(x["ymd_date"] for x in previous):
        raise QualityError("mart: latest month regressed")
