import json
import shutil
from datetime import date
from pathlib import Path

import pyarrow.parquet as pq
import pytest

from retail_pipeline.cli import run_local
from retail_pipeline.contracts import QualityError, load_contract, normalize
from retail_pipeline.monthly import build_mart, check_publication

CONTRACT = Path("contracts/datasets.yaml")
FIXTURES = Path("tests/fixtures")
RUN_DATE = date(2024, 3, 1)


@pytest.fixture
def datasets():
    contract = load_contract(CONTRACT)
    return {
        name: normalize((FIXTURES / f"{name}.csv").read_bytes(), name, contract, RUN_DATE)
        for name in contract["datasets"]
    }


def test_publishes_expected_monthly_values_and_msic(datasets):
    mart = build_mart(datasets, RUN_DATE, load_contract(CONTRACT))
    assert len(mart) == 4
    january = next(x for x in mart if x["ymd_date"] == "2024-01-01" and x["group_code"] == "451")
    assert january["ron95"] == 3
    assert january["ron97"] == 4
    assert january["sales"] == 40
    assert january["group_name"] == "Sale of motor vehicles"


def test_excludes_current_month(datasets):
    rows = build_mart(datasets, date(2024, 2, 15), load_contract(CONTRACT))
    assert {row["ymd_date"] for row in rows} == {"2024-01-01"}


@pytest.mark.parametrize(
    "replacement",
    ["abs,2024-01-01,,110,109", "abs,2024-01-01,nan,110,109", "abs,2024-01-02,100,110,109"],
)
def test_rejects_invalid_required_values(replacement):
    payload = ("series,date,sales,volume,volume_sa\n" + replacement + "\n").encode()
    with pytest.raises(QualityError):
        normalize(payload, "iowrt", load_contract(CONTRACT), RUN_DATE)


def test_rejects_duplicate_primary_keys():
    payload = (FIXTURES / "iowrt.csv").read_bytes() + b"abs,2024-01-01,100,110,109\n"
    with pytest.raises(QualityError, match="duplicate"):
        normalize(payload, "iowrt", load_contract(CONTRACT), RUN_DATE)


def test_rejects_missing_week(datasets):
    datasets["fuelprice"] = [row for row in datasets["fuelprice"] if row["date"] != "2024-01-11"]
    with pytest.raises(QualityError, match="missing week"):
        build_mart(datasets, RUN_DATE, load_contract(CONTRACT))


def test_rejects_missing_month_boundary(datasets):
    datasets["fuelprice"] = [row for row in datasets["fuelprice"] if row["date"] >= "2024-01-04"]
    with pytest.raises(QualityError, match="incomplete"):
        build_mart(datasets, RUN_DATE, load_contract(CONTRACT))


def test_rejects_unknown_msic(datasets):
    datasets["msic"] = []
    with pytest.raises(QualityError, match="unknown MSIC"):
        build_mart(datasets, RUN_DATE, load_contract(CONTRACT))


def test_rejects_stale_external_data():
    with pytest.raises(QualityError, match="stale"):
        normalize(
            (FIXTURES / "fuelprice.csv").read_bytes(),
            "fuelprice",
            load_contract(CONTRACT),
            date(2024, 4, 1),
        )


def test_repeated_run_uses_frozen_inputs(tmp_path):
    fixtures = tmp_path / "fixtures"
    shutil.copytree(FIXTURES, fixtures)
    output = tmp_path / "out"
    first = run_local(fixtures, output, RUN_DATE, CONTRACT)
    initial = pq.read_table(first).to_pylist()
    (fixtures / "iowrt.csv").write_text("broken input")
    second = run_local(fixtures, output, RUN_DATE, CONTRACT)
    assert second == first
    assert pq.read_table(second).to_pylist() == initial


def test_quality_failure_preserves_publication_and_quarantines_input(tmp_path):
    fixtures = tmp_path / "fixtures"
    shutil.copytree(FIXTURES, fixtures)
    output = tmp_path / "out"
    run_local(fixtures, output, RUN_DATE, CONTRACT)
    before = (output / "published.json").read_bytes()
    (fixtures / "iowrt.csv").write_text("bad,header\n1,2\n")
    with pytest.raises(QualityError):
        run_local(fixtures, output, date(2024, 3, 2), CONTRACT)
    assert (output / "published.json").read_bytes() == before
    assert list((output / "quarantine").rglob("reason.json"))


def test_rejects_old_publication(tmp_path):
    run_local(FIXTURES, tmp_path, RUN_DATE, CONTRACT)
    with pytest.raises(QualityError, match="older"):
        run_local(FIXTURES, tmp_path, date(2024, 2, 29), CONTRACT)


def test_rejects_row_count_jump(datasets):
    rows = build_mart(datasets, RUN_DATE, load_contract(CONTRACT))
    with pytest.raises(QualityError, match="row count"):
        check_publication(rows[:1], rows, 0.5)


def test_published_pointer_references_real_parquet(tmp_path):
    run_local(FIXTURES, tmp_path, RUN_DATE, CONTRACT)
    pointer = json.loads((tmp_path / "published.json").read_text())
    assert pq.read_table(tmp_path / pointer["path"]).num_rows == 4
