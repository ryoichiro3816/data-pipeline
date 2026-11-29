"""Lambda entry points for ingestion, gated publication, cleanup, and email."""

import json
import os
import re
import subprocess
import time
import uuid
from datetime import UTC, date, datetime
from pathlib import Path
from typing import Any, cast

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

from retail_pipeline.contracts import QualityError, load_contract, normalize, validate_references
from retail_pipeline.storage import digest, download, json_bytes, parquet_bytes


def client(service: str) -> Any:
    return cast(Any, boto3).client(
        service,
        config=Config(connect_timeout=3, read_timeout=10, retries={"total_max_attempts": 2}),
    )


def table() -> Any:
    return boto3.resource("dynamodb").Table(os.environ["STATE_TABLE"])


def identifier(value: str) -> str:
    if not re.fullmatch("[a-z][a-z0-9_]*", value):
        raise ValueError(f"invalid SQL identifier: {value!r}")
    return value


def owner(run_id: str) -> None:
    item = table().get_item(Key={"pk": "writer"}, ConsistentRead=True).get("Item", {})
    if item.get("owner") != run_id:
        raise RuntimeError("writer lock is not owned by this execution")


def get_json(key: str) -> Any:
    try:
        response = client("s3").get_object(Bucket=os.environ["DATA_BUCKET"], Key=key)
        return json.loads(response["Body"].read())
    except ClientError as error:
        if error.response["Error"]["Code"] in ("NoSuchKey", "404"):
            return None
        raise


def put(key: str, payload: bytes, immutable: bool = False) -> None:
    options = {"IfNoneMatch": "*"} if immutable else {}
    try:
        client("s3").put_object(Bucket=os.environ["DATA_BUCKET"], Key=key, Body=payload, **options)
    except ClientError as error:
        if not immutable or error.response["Error"]["Code"] != "PreconditionFailed":
            raise


def ingest(event: dict[str, Any]) -> dict[str, Any]:
    run_id = event["run_id"]
    if not re.fullmatch("[a-zA-Z0-9_-]{1,80}", run_id):
        raise ValueError("invalid run_id")
    request = event.get("request", event)
    run_date = date.fromisoformat(request.get("run_date") or datetime.now(UTC).date().isoformat())
    contract_path = os.environ.get("CONTRACT_PATH", "contracts/datasets.yaml")
    contract = load_contract(contract_path)
    contract_hash = digest(Path(contract_path).read_bytes())
    try:
        table().put_item(
            Item={"pk": "writer", "owner": run_id, "run_date": str(run_date)},
            ConditionExpression="attribute_not_exists(pk)",
        )
    except ClientError as error:
        if error.response["Error"]["Code"] != "ConditionalCheckFailedException":
            raise
        owner(run_id)
    previous = (
        table().get_item(Key={"pk": "publication_floor"}, ConsistentRead=True).get("Item", {})
    )
    if previous.get("run_date", "") > str(run_date):
        raise QualityError("cannot publish older run_date")
    key = f"manifests/{run_date}.json"
    frozen = get_json(key)
    if frozen:
        if frozen["contract_hash"] != contract_hash:
            raise QualityError("frozen input contract changed; use explicit migration")
        return {"run_id": run_id, "run_date": str(run_date), "snapshots": frozen["snapshots"]}
    datasets = {}
    snapshots = {}
    for name, spec in contract["datasets"].items():
        payload = download(spec["url"])
        snapshot = digest(payload + contract_hash.encode())
        try:
            rows = normalize(payload, name, contract, run_date)
        except QualityError as error:
            prefix = f"quarantine/{run_id}/{name}"
            put(f"{prefix}/input.csv", payload, immutable=True)
            put(f"{prefix}/reason.json", json_bytes({"error": str(error)}), immutable=True)
            raise
        datasets[name] = rows
        snapshots[name] = snapshot
        put(f"raw/{name}/snapshot_id={snapshot}/data.parquet", parquet_bytes(rows), immutable=True)
    try:
        validate_references(datasets)
    except QualityError as error:
        put(
            f"quarantine/{run_id}/references.json",
            json_bytes({"error": str(error)}),
            immutable=True,
        )
        raise
    put(
        key,
        json_bytes(
            {"run_date": str(run_date), "snapshots": snapshots, "contract_hash": contract_hash}
        ),
        immutable=True,
    )
    put(f"quality-results/{run_id}/ingestion.json", json_bytes({"status": "passed"}))
    return {"run_id": run_id, "run_date": str(run_date), "snapshots": snapshots}


def query(sql: str, token: str) -> list[list[str | None]]:
    athena = client("athena")
    response = athena.start_query_execution(
        QueryString=sql,
        WorkGroup=os.environ["ATHENA_WORKGROUP"],
        ClientRequestToken=digest((token + sql).encode()),
    )
    query_id = response["QueryExecutionId"]
    for _ in range(60):
        execution = athena.get_query_execution(QueryExecutionId=query_id)["QueryExecution"]
        status = execution["Status"]["State"]
        if status == "SUCCEEDED":
            rows = athena.get_query_results(QueryExecutionId=query_id)["ResultSet"]["Rows"]
            return [[cell.get("VarCharValue") for cell in row["Data"]] for row in rows]
        if status in ("FAILED", "CANCELLED"):
            raise RuntimeError(execution["Status"].get("StateChangeReason", status))
        time.sleep(1)
    athena.stop_query_execution(QueryExecutionId=query_id)
    raise TimeoutError("Athena query exceeded application deadline")


def stats(relation: str, token: str) -> tuple[int, str]:
    rows = query(
        f"SELECT count(*) AS n, cast(max(ymd_date) AS varchar) AS latest FROM {relation}", token
    )
    return int(rows[1][0] or "0"), rows[1][1] or ""


def transform(event: dict[str, Any]) -> dict[str, Any]:
    run_id, run_date = event["run_id"], event["run_date"]
    owner(run_id)
    candidate = identifier(os.environ["CANDIDATE_DATABASE_PREFIX"] + uuid.uuid4().hex)
    analytics = identifier(os.environ["ANALYTICS_DATABASE"])
    attempt = uuid.uuid4().hex
    work = Path("/tmp") / attempt
    work.mkdir()
    environment = dict(
        os.environ,
        CANDIDATE_DATABASE=candidate,
        DBT_PROFILES_DIR=os.environ.get("DBT_PROJECT_DIR", "/var/task/dbt"),
        DBT_SEND_ANONYMOUS_USAGE_STATS="false",
        HOME=str(work),
    )
    contract = load_contract(os.environ.get("CONTRACT_PATH", "contracts/datasets.yaml"))
    variables = {
        "run_date": run_date,
        "snapshots": event["snapshots"],
        "analysis_start": contract["analysis"]["start_date"],
    }
    command = [
        "dbt",
        "build",
        "--project-dir",
        environment["DBT_PROFILES_DIR"],
        "--target",
        "athena",
        "--target-path",
        str(work / "target"),
        "--log-path",
        str(work / "logs"),
        "--vars",
        json.dumps(variables),
    ]
    try:
        subprocess.run(command, env=environment, check=True, timeout=500)
        owner(run_id)
        relation = f"{candidate}.mart_retail_fuel_monthly"
        count, latest = stats(relation, run_id)
        previous = table().get_item(Key={"pk": "publication"}, ConsistentRead=True).get("Item")
        if previous:
            if previous["run_date"] > run_date:
                raise QualityError("newer publication already exists")
            old_count, old_latest = stats(f"{analytics}.retail_fuel_monthly", run_id)
            threshold = contract["analysis"]["maximum_row_change_fraction"]
            if old_count and abs(count - old_count) / old_count > threshold:
                raise QualityError("row count changed beyond threshold")
            if latest < old_latest:
                raise QualityError("latest published month would regress")
        if count == 0:
            raise QualityError("empty candidate")
        put(
            f"quality-results/{run_id}/{attempt}/publication.json",
            json_bytes(
                {"status": "passed", "rows": count, "latest": latest, "candidate": candidate}
            ),
        )
        owner(run_id)
        floor = (
            table().get_item(Key={"pk": "publication_floor"}, ConsistentRead=True).get("Item", {})
        )
        if floor.get("run_date", "") > run_date:
            raise QualityError("newer publication intent already exists")
        table().put_item(
            Item={
                "pk": "publication_floor",
                "run_date": run_date,
                "run_id": run_id,
                "candidate": candidate,
            }
        )
        query(
            f"CREATE OR REPLACE VIEW {analytics}.retail_fuel_monthly AS SELECT * FROM {relation}",
            run_id,
        )
        table().put_item(
            Item={
                "pk": "publication",
                "run_date": run_date,
                "run_id": run_id,
                "candidate": candidate,
            }
        )
        return {"candidate": candidate, "rows": count, "run_id": run_id}
    except Exception as error:
        put(
            f"quarantine/{run_id}/{attempt}/transform.json",
            json_bytes({"error": str(error), "candidate": candidate}),
        )
        raise
    finally:
        for artifact in work.rglob("*"):
            if artifact.is_file():
                put(
                    f"quality-results/{run_id}/{attempt}/{artifact.relative_to(work)}",
                    artifact.read_bytes(),
                )


def release(event: dict[str, Any]) -> dict[str, str]:
    run_id = event["run_id"]
    state = table().get_item(Key={"pk": "writer"}, ConsistentRead=True).get("Item", {})
    if state.get("owner") != run_id:
        return {"status": "not_owner"}
    athena = client("athena")
    ids = []
    paginator = athena.get_paginator("list_query_executions")
    for page in paginator.paginate(WorkGroup=os.environ["ATHENA_WORKGROUP"]):
        ids.extend(page["QueryExecutionIds"])
    for start in range(0, len(ids), 50):
        executions = athena.batch_get_query_execution(QueryExecutionIds=ids[start : start + 50])
        if executions.get("UnprocessedQueryExecutionIds"):
            raise RuntimeError("cannot confirm query completion; retain writer lock")
        active = [
            q["QueryExecutionId"]
            for q in executions["QueryExecutions"]
            if q["Status"]["State"] in ("QUEUED", "RUNNING")
        ]
        for query_id in active:
            athena.stop_query_execution(QueryExecutionId=query_id)
            for _ in range(30):
                status = athena.get_query_execution(QueryExecutionId=query_id)
                if status["QueryExecution"]["Status"]["State"] not in ("QUEUED", "RUNNING"):
                    break
                time.sleep(1)
            else:
                raise RuntimeError("query still active; retain writer lock")
    table().delete_item(
        Key={"pk": "writer"},
        ConditionExpression="#owner = :owner",
        ExpressionAttributeNames={"#owner": "owner"},
        ExpressionAttributeValues={":owner": run_id},
    )
    return {"status": "released"}


def notify(event: dict[str, Any]) -> dict[str, str]:
    detail = event.get("detail", {})
    notification_id = event.get("id") or digest(json_bytes(event))
    key = f"notification#{notification_id}"
    if table().get_item(Key={"pk": key}, ConsistentRead=True).get("Item"):
        return {"status": "already_sent"}
    put(f"failures/{notification_id}.json", json_bytes(event), immutable=True)
    body = json.dumps(detail, ensure_ascii=False, indent=2)
    arn = detail.get("executionArn")
    if arn:
        execution = client("stepfunctions").describe_execution(executionArn=arn)
        body += "\n\n" + json.dumps(execution, default=str, ensure_ascii=False, indent=2)
    response = client("ses").send_email(
        Source=os.environ["SES_SENDER"],
        Destination={"ToAddresses": [os.environ["NOTIFICATION_RECIPIENT"]]},
        Message={
            "Subject": {"Data": f"Retail ETL: {detail.get('status', 'alarm')}", "Charset": "UTF-8"},
            "Body": {"Text": {"Data": body[:50000], "Charset": "UTF-8"}},
        },
    )
    table().put_item(
        Item={
            "pk": key,
            "message_id": response["MessageId"],
            "expires_at": int(time.time()) + 30 * 86400,
        }
    )
    return {"status": "sent"}


def handler(event: dict[str, Any], context: Any) -> Any:
    operation = event.get("operation") or os.environ["OPERATION"]
    return {"ingest": ingest, "transform": transform, "release": release, "notify": notify}[
        operation
    ](event)
