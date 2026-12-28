"""Entry point: python -m app. Uvicorn handles SIGTERM gracefully."""
import uvicorn

from app.config import load_settings
from app.main import create_app


def main() -> None:
    settings = load_settings()
    uvicorn.run(
        create_app(settings),
        host="0.0.0.0",
        port=settings.port,
        log_config=None,  # keep our JSON formatter
        access_log=False,  # the middleware already logs each request
        timeout_graceful_shutdown=20,
    )


if __name__ == "__main__":
    main()
