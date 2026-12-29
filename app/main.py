"""FastAPI service exposing /, /health and /metrics."""
import logging
import time

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import (
    CONTENT_TYPE_LATEST,
    CollectorRegistry,
    Counter,
    Histogram,
    generate_latest,
)

from app.config import Settings, load_settings
from app.logging_config import setup_logging

logger = logging.getLogger("app")


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or load_settings()
    setup_logging(settings.log_level)

    app = FastAPI(title="DevOps Task", version=settings.version)
    registry = CollectorRegistry()
    requests_total = Counter(
        "http_requests_total", "Total HTTP requests",
        ["method", "path", "status"], registry=registry,
    )
    errors_total = Counter(
        "http_errors_total", "HTTP requests that ended in a 5xx error",
        ["method", "path"], registry=registry,
    )
    latency = Histogram(
        "http_request_duration_seconds", "HTTP request latency",
        ["method", "path"], registry=registry,
    )

    @app.middleware("http")
    async def observe(request: Request, call_next):
        start = time.perf_counter()
        status = 500
        try:
            response = await call_next(request)
            status = response.status_code
            return response
        except Exception:
            logger.exception("unhandled error")
            return JSONResponse({"detail": "Internal Server Error"}, status_code=500)
        finally:
            duration = time.perf_counter() - start
            # Route template, not the raw URL, keeps label cardinality low.
            route = request.scope.get("route")
            path = getattr(route, "path", "unmatched")
            requests_total.labels(request.method, path, str(status)).inc()
            latency.labels(request.method, path).observe(duration)
            if status >= 500:
                errors_total.labels(request.method, path).inc()
            logger.log(
                logging.ERROR if status >= 500 else logging.INFO,
                "request completed",
                extra={
                    "method": request.method,
                    "path": path,
                    "status": status,
                    "duration_ms": round(duration * 1000, 2),
                    "environment": settings.environment,
                },
            )

    @app.get("/")
    def root():
        return {
            "message": "Hello from DevOps Task!",
            "status": "running",
            "version": settings.version,
        }

    @app.get("/health")
    def health():
        return {"status": "ok"}

    @app.get("/metrics")
    def metrics():
        return Response(generate_latest(registry), media_type=CONTENT_TYPE_LATEST)

    # Off by default. Enabled only in the local monitoring demo to create an error spike.
    if settings.error_endpoint:
        @app.get("/simulate-error")
        def simulate_error():
            raise RuntimeError("simulated failure")

    return app
