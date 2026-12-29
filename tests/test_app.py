import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app


@pytest.fixture
def app():
    return create_app(Settings(port=8080, log_level="INFO", environment="test", version="9.9.9"))


@pytest.fixture
def client(app):
    return TestClient(app)


def test_root(client):
    response = client.get("/")
    assert response.status_code == 200
    assert response.json() == {
        "message": "Hello from DevOps Task!",
        "status": "running",
        "version": "9.9.9",
    }


def test_health(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


def test_metrics_counts_requests_and_latency(client):
    client.get("/")
    body = client.get("/metrics").text
    assert 'http_requests_total{method="GET",path="/",status="200"} 1.0' in body
    assert "http_request_duration_seconds_bucket" in body


def test_errors_are_counted(app, client):
    @app.get("/boom")
    def boom():
        raise RuntimeError("boom")

    assert client.get("/boom").status_code == 500
    body = client.get("/metrics").text
    assert 'http_errors_total{method="GET",path="/boom"} 1.0' in body


def test_error_endpoint_is_off_by_default(client):
    assert client.get("/simulate-error").status_code == 404


def test_error_endpoint_when_enabled():
    settings = Settings(8080, "INFO", "test", "9.9.9", error_endpoint=True)
    assert TestClient(create_app(settings)).get("/simulate-error").status_code == 500
