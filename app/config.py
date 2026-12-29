"""All runtime configuration comes from environment variables."""
import os
from dataclasses import dataclass


@dataclass(frozen=True)
class Settings:
    port: int
    log_level: str
    environment: str
    version: str
    error_endpoint: bool = False


def load_settings() -> Settings:
    return Settings(
        port=int(os.getenv("PORT", "8080")),
        log_level=os.getenv("LOG_LEVEL", "INFO").upper(),
        environment=os.getenv("ENVIRONMENT", "local"),
        version=os.getenv("APP_VERSION", "0.1.0"),
        error_endpoint=os.getenv("ENABLE_ERROR_ENDPOINT", "false").lower() == "true",
    )
