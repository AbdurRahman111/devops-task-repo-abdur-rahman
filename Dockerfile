FROM python:3.13.18-alpine3.25 AS builder
WORKDIR /build
RUN python -m venv /venv
COPY requirements.txt .
RUN /venv/bin/pip install --no-cache-dir -r requirements.txt \
    && /venv/bin/pip uninstall -y pip

FROM python:3.13.18-alpine3.25
ARG APP_VERSION=0.1.0
ARG VCS_REF=unknown
LABEL org.opencontainers.image.title="devops-task" \
      org.opencontainers.image.description="DevOps assessment web service" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${VCS_REF}"

ENV APP_VERSION=${APP_VERSION} \
    PORT=8080 \
    PATH="/venv/bin:${PATH}" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# pip is not needed at runtime; removing it shrinks the attack surface.
RUN addgroup -S -g 10001 app && adduser -S -u 10001 -G app app \
    && python -m pip uninstall -y pip

WORKDIR /app
COPY --from=builder /venv /venv
COPY app ./app
USER 10001:10001
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
    CMD ["python", "-c", "import os,urllib.request; urllib.request.urlopen(f'http://127.0.0.1:{os.environ[\"PORT\"]}/health', timeout=2)"]

CMD ["python", "-m", "app"]
