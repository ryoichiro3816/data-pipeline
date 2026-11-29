"""Immutable Parquet snapshots shared by local and AWS runners."""

import hashlib
import io
import json
import urllib.request
from typing import Any

import pyarrow as pa
import pyarrow.parquet as pq

from retail_pipeline.contracts import QualityError, Row


def download(url: str, maximum_bytes: int = 25_000_000) -> bytes:
    if not url.startswith("https://"):
        raise ValueError("source URL must use https")
    with urllib.request.urlopen(url, timeout=45) as response:
        payload = response.read(maximum_bytes + 1)
    if not payload or len(payload) > maximum_bytes:
        raise QualityError("empty source or source exceeds size limit")
    return payload


def parquet_bytes(rows: list[Row]) -> bytes:
    sink = io.BytesIO()
    pq.write_table(pa.Table.from_pylist(rows), sink, compression="snappy")
    return sink.getvalue()


def json_bytes(value: Any) -> bytes:
    return (json.dumps(value, sort_keys=True, ensure_ascii=False, indent=2) + "\n").encode()


def digest(payload: bytes) -> str:
    return hashlib.sha256(payload).hexdigest()
