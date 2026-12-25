# syntax=docker/dockerfile:1
#
# Tildeck relay agent image.
#
#   docker build -t tildeck-agent:dev ./agent
#
# Stages:
#   deps     Python dependencies from uv.lock into /opt/venv (no dev tools)
#   test     deps + dev tools + tests (scripts/verify.sh, CI)
#   runtime  the published image: the agent, venv, non-root user

ARG PYTHON_IMAGE=python:3.14-slim@sha256:51dafde81dbdb6ebde285137a295cf18a47ca95234fe388a343719cb97305b3d
ARG UV_IMAGE=ghcr.io/astral-sh/uv:0.12.9@sha256:8b940d3a9d65bed080436972241af2e21c84b5e8c9193f7014ed71479ee795ff

FROM ${UV_IMAGE} AS uv


FROM ${PYTHON_IMAGE} AS deps

COPY --from=uv /uv /uvx /bin/

ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never \
    UV_PROJECT_ENVIRONMENT=/opt/venv

WORKDIR /app
COPY pyproject.toml uv.lock ./
RUN uv sync --locked --no-dev


FROM deps AS test

RUN uv sync --locked
ENV PATH=/opt/venv/bin:$PATH \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    WEBSOCKETS_MAX_REDIRECTS=1

COPY tildeck_agent.py ./
COPY tests ./tests

RUN groupadd --system app \
    && useradd --system --gid app --home-dir /app --shell /usr/sbin/nologin app \
    && chown -R app:app /app
USER app


FROM ${PYTHON_IMAGE} AS runtime

# WEBSOCKETS_MAX_REDIRECTS: the library drops the token and follows a
# redirect to another host; with 1 it stops at the redirect, and the agent
# says that TILDECK_SERVER is not the final address.
ENV PATH=/opt/venv/bin:$PATH \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    WEBSOCKETS_MAX_REDIRECTS=1

WORKDIR /app
COPY --from=deps /opt/venv /opt/venv
COPY tildeck_agent.py ./

RUN groupadd --system app \
    && useradd --system --gid app --home-dir /app --shell /usr/sbin/nologin app
USER app

# The file exists only while the server accepts this agent.
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
    CMD ["test", "-f", "/tmp/connected"]

CMD ["python", "tildeck_agent.py"]
