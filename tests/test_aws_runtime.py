from unittest.mock import MagicMock

import pytest

from retail_pipeline import aws_runtime as runtime


def test_notification_sends_to_configured_gmail_and_preserves_event(monkeypatch):
    db = MagicMock()
    db.get_item.return_value = {}
    ses = MagicMock()
    ses.send_email.return_value = {"MessageId": "message-1"}
    saved = []
    monkeypatch.setattr(runtime, "table", lambda: db)
    monkeypatch.setattr(runtime, "client", lambda service: ses)
    monkeypatch.setattr(runtime, "put", lambda *args, **kwargs: saved.append(args))
    monkeypatch.setenv("SES_SENDER", "etl@example.com")
    monkeypatch.setenv("NOTIFICATION_RECIPIENT", "owner@gmail.com")
    assert runtime.notify({"id": "event-1", "detail": {"status": "FAILED"}})["status"] == "sent"
    assert ses.send_email.call_args.kwargs["Destination"]["ToAddresses"] == ["owner@gmail.com"]
    assert saved[0][0] == "failures/event-1.json"
    db.put_item.assert_called_once()


def test_failed_email_can_be_retried(monkeypatch):
    db = MagicMock()
    db.get_item.return_value = {}
    ses = MagicMock()
    ses.send_email.side_effect = RuntimeError("delivery failed")
    monkeypatch.setattr(runtime, "table", lambda: db)
    monkeypatch.setattr(runtime, "client", lambda service: ses)
    monkeypatch.setattr(runtime, "put", lambda *args, **kwargs: None)
    monkeypatch.setenv("SES_SENDER", "etl@example.com")
    monkeypatch.setenv("NOTIFICATION_RECIPIENT", "owner@gmail.com")
    with pytest.raises(RuntimeError, match="delivery"):
        runtime.notify({"id": "event-1", "detail": {"status": "FAILED"}})
    db.put_item.assert_not_called()


def test_cannot_release_another_executions_lock(monkeypatch):
    db = MagicMock()
    db.get_item.return_value = {"Item": {"owner": "other"}}
    monkeypatch.setattr(runtime, "table", lambda: db)
    assert runtime.release({"run_id": "mine"})["status"] == "not_owner"
    db.delete_item.assert_not_called()


def test_failed_dbt_never_updates_public_view(monkeypatch, tmp_path):
    monkeypatch.setattr(runtime, "owner", lambda run_id: None)
    monkeypatch.setattr(runtime, "put", lambda *args, **kwargs: None)
    monkeypatch.setenv("CANDIDATE_DATABASE_PREFIX", "retail_candidate_")
    monkeypatch.setenv("ANALYTICS_DATABASE", "analytics")
    monkeypatch.setenv("CONTRACT_PATH", "contracts/datasets.yaml")
    monkeypatch.setattr(
        runtime.subprocess, "run", MagicMock(side_effect=RuntimeError("dbt failed"))
    )
    query = MagicMock()
    monkeypatch.setattr(runtime, "query", query)
    with pytest.raises(RuntimeError, match="dbt failed"):
        runtime.transform({"run_id": "mine", "run_date": "2024-03-01", "snapshots": {}})
    query.assert_not_called()
