# syntax=docker/dockerfile:1

# Image for running this dbt project as a GCP Cloud Run Job.
# Build: docker build --platform linux/amd64 -t dbt-base .
# Run:   docker run --rm -e DBT_GCP_PROJECT=... dbt-base build
#        (arguments are passed to dbt; see scripts/entrypoint.sh)

# ---- builder: resolve the locked environment with uv -------------------------
FROM ghcr.io/astral-sh/uv:python3.14-trixie-slim@sha256:e77ac878fd4efce2e1def4c187ce5c96b81ad57ef7a744adb29e668650479e02 AS builder

ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never

WORKDIR /app
COPY pyproject.toml uv.lock .python-version ./
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --locked --no-dev --no-install-project

# ---- runtime ------------------------------------------------------------------
# Same Python build as the uv image above, so the venv's interpreter path resolves.
FROM python:3.15-slim-trixie@sha256:0f67aa500f18586fe4e9bb124c4431661e28e5254fddab76027fc8b8fc751b8a AS runtime

RUN groupadd --gid 10001 dbt \
    && useradd --uid 10001 --gid dbt --create-home --home-dir /home/dbt --shell /usr/sbin/nologin dbt

ENV PATH=/app/.venv/bin:$PATH \
    HOME=/home/dbt \
    PYTHONUNBUFFERED=1 \
    DBT_TARGET=prod \
    DBT_ENGINE_SEND_ANONYMOUS_USAGE_STATS=false

WORKDIR /app
RUN chown dbt:dbt /app

COPY --from=builder --chown=dbt:dbt /app/.venv /app/.venv
COPY --chown=dbt:dbt dbt_project.yml profiles.yml packages.yml package-lock.yml .sqlfluff ./
COPY --chown=dbt:dbt models ./models
COPY --chown=dbt:dbt macros ./macros
COPY --chown=dbt:dbt seeds ./seeds
COPY --chown=dbt:dbt snapshots ./snapshots
COPY --chown=dbt:dbt tests ./tests
COPY --chown=dbt:dbt analyses ./analyses
COPY --chown=dbt:dbt --chmod=755 scripts ./scripts

USER dbt

# Bake dbt packages and the ADBC database drivers into the image: Cloud Run Job
# tasks start from a clean filesystem, so nothing should be downloaded at runtime.
# `install-drivers` fetches every supported warehouse (~530 MB); keep only BigQuery
# and dbt's own driver.
RUN dbt deps \
    && dbt system install-drivers \
    && find "$HOME/.cache/com.getdbt/adbc" -name 'libadbc_driver_*.so' \
        ! -name 'libadbc_driver_bigquery-*' ! -name 'libadbc_driver_dbt-*' -delete

# Runs dbt with the given arguments. After a successful plain `build` (no other arguments), it uploads
# target/manifest.json to gs://$DBT_STATE_BUCKET when that variable is set (Slim CI state).
ENTRYPOINT ["/app/scripts/entrypoint.sh"]
CMD ["build"]
