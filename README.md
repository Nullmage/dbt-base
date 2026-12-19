# dbt-base

Slim dbt template project for BigQuery.

- **dbt v2** (`dbt` 2.x on PyPI): the Rust engine. BigQuery support is built in, so no separate adapter package is needed.
- **Python 3.14**, managed with [uv](https://docs.astral.sh/uv/) via `pyproject.toml` / `uv.lock`.
- **pre-commit** with dbt's built-in SQL linter (`dbt lint`) and formatter (`dbt format`), configured in `.sqlfluff`.

## Setup

```sh
uv sync                                   # create .venv with dbt + dev tools
uv run pre-commit install                 # enable git hooks
cp .env.example .env                      # then fill in your values and load them into your shell
gcloud auth application-default login     # credentials for the `dev` target (oauth)
uv run dbt deps                           # install dbt packages (dbt_utils)
uv run dbt debug                          # check the BigQuery connection
```

`profiles.yml` lives in the project root and reads all settings from environment variables:

| Variable | Used for | Default |
|---|---|---|
| `DBT_GCP_PROJECT` | GCP project (`database`) | `your-gcp-project` |
| `DBT_DATASET` | Target dataset (`schema`) | `dbt_dev` (dev) / `analytics` (prod) |
| `DBT_LOCATION` | BigQuery location | `EU` |
| `DBT_TARGET` | Active target | `dev` (`prod` in the Docker image) |

Both targets use Application Default Credentials (`method: oauth`). Locally that means your `gcloud auth application-default login`. On Cloud Run it means the job's attached service account. No keyfiles are needed.

On the first run against BigQuery, dbt downloads the BigQuery driver from the dbt Labs CDN and caches it locally.

## Everyday commands

```sh
uv run dbt build                          # run + test everything
uv run dbt build -s staging               # a subset
uv run dbt lint                           # lint all SQL
uv run dbt lint --fix models/marts/x.sql  # autofix a file
uv run dbt format                         # format all SQL
uv run pre-commit run --all-files         # run every hook
```

Lint and format run offline: they don't connect to the warehouse or need credentials.

## Project layout

```
models/
  staging/       # 1:1 with sources: rename, cast, light cleanup  (stg_<source>__<entity>)
  intermediate/  # reusable business logic                       (int_<entity>_<verb>)
  marts/         # consumer-facing facts and dimensions          (fct_<entity>, dim_<entity>)
macros/          # generate_schema_name: prefix custom schemas outside prod
seeds/ snapshots/ tests/ analyses/
```

Materialization is set per layer in `dbt_project.yml`:

| Layer | Materialization | Persist docs to BigQuery |
|---|---|---|
| `staging` | view | no |
| `intermediate` | ephemeral | no |
| `marts` | table | yes (table and column descriptions) |

dbt v2 validates `dbt_project.yml` strictly. Until a layer contains at least one model, dbt prints an `UnusedResourceConfigPath` warning for it. The warning is harmless and goes away once you add a model.

## Linting and formatting

- `.sqlfluff` holds the rule config (BigQuery dialect, lowercase keywords/identifiers/functions, explicit aliases, trailing commas, 120-char lines). `dbt lint` needs `templater = dbt` there.
- `.sqlfluffignore` excludes paths from linting.
- The pre-commit hooks run in this order on staged SQL files:
  1. `dbt lint --fix` fixes what it can automatically.
  2. `dbt format` fixes layout across the project.
  3. `dbt lint` checks again, treating every remaining violation as an error.

  If steps 1 or 2 change a file, the commit stops: review the changes, `git add`, and commit again. If step 3 finds a violation that can't be fixed automatically (for example a column expression without an alias), the commit is blocked until you fix it by hand.

  The only warning that doesn't block is `UnusedResourceConfigPath`, so empty layers don't stop commits.

## Docker image

The [Dockerfile](Dockerfile) builds an image for running the project as a **Cloud Run Job**:

- **Multi-stage build:** uv resolves the locked environment, and the runtime stage is `python:3.14-slim-trixie`. Both base images are pinned by digest and kept current by Dependabot.
- **Non-root:** it runs as user `dbt` (uid 10001).
- **Nothing downloaded at runtime:** the image already contains the dbt packages and the BigQuery ADBC driver, so it works without internet access. The other warehouse drivers are removed to keep the image at about 640 MB.
- **Defaults:** `DBT_TARGET=prod` and telemetry off. `ENTRYPOINT ["dbt"]` with `CMD ["build"]`, so any dbt command can be passed as arguments.

```sh
docker build --platform linux/amd64 -t dbt-base .
docker run --rm dbt-base parse
```

## Deploy to a Cloud Run Job

One-time setup (replace `PROJECT`, `REGION` and the dataset):

```sh
gcloud services enable run.googleapis.com artifactregistry.googleapis.com cloudbuild.googleapis.com bigquery.googleapis.com
gcloud artifacts repositories create dbt --repository-format=docker --location=REGION

# Runtime identity for the job: BigQuery access only, no keys.
gcloud iam service-accounts create dbt-runner
SA=dbt-runner@PROJECT.iam.gserviceaccount.com
gcloud projects add-iam-policy-binding PROJECT --member="serviceAccount:$SA" --role=roles/bigquery.jobUser
gcloud projects add-iam-policy-binding PROJECT --member="serviceAccount:$SA" --role=roles/bigquery.dataEditor
```

Build and push the image, then create or update the job:

```sh
IMAGE=REGION-docker.pkg.dev/PROJECT/dbt/dbt-base:latest
gcloud builds submit --tag "$IMAGE"          # or: docker build --platform linux/amd64 -t "$IMAGE" . && docker push "$IMAGE"

gcloud run jobs deploy dbt-base \
  --image "$IMAGE" \
  --region REGION \
  --service-account "$SA" \
  --set-env-vars DBT_GCP_PROJECT=PROJECT,DBT_DATASET=analytics,DBT_LOCATION=EU \
  --memory 2Gi --cpu 2 \
  --task-timeout 1h \
  --max-retries 0
```

Run it:

```sh
gcloud run jobs execute dbt-base --region REGION --wait                               # dbt build
gcloud run jobs execute dbt-base --region REGION --args=build,--select,marts --wait   # any other command
```

To run it on a schedule, add a Cloud Scheduler trigger: in the console, open the job, go to **Triggers**, and add a scheduler trigger. It calls the job's `:run` endpoint with a service account that has `roles/run.invoker`.

Notes:

- `--max-retries 0` stops a failed `dbt build` from being retried blindly. dbt exits non-zero when any model or test fails, so the execution shows as failed.
- `--task-timeout` is the safety net. If BigQuery can't be reached, dbt keeps retrying rather than exiting.
- Grant `roles/bigquery.dataEditor` on specific datasets instead of the whole project if you want tighter access. Add `roles/bigquery.dataViewer` on the source datasets if they live in another project.
- Authentication through the attached service account was checked locally, with no network and no credentials: dbt fails with "could not find default credentials", which shows it uses the standard ADC chain. It hasn't been run on a real Cloud Run Job yet, so the first `gcloud run jobs execute` is the end-to-end test.

## CI

GitHub Actions ([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs on every PR and every push to `main`:

- `check` runs `uv sync --locked`, `dbt deps`, all pre-commit hooks and `dbt parse`. `main` is protected and needs `check` to pass before a PR can merge.
- `docker` builds the image for linux/amd64 and runs `dbt parse` inside it with networking turned off.

Dependabot opens weekly updates for uv, pre-commit, GitHub Actions and the Docker base images.

## License and telemetry

The `dbt` v2 package is free to use under the proprietary [dbt Product License Agreement](https://www.getdbt.com/dbt-product-license-agreement). `dbt-oss` is the Apache-2.0 build, without the linter and language server. The two can't be installed in the same environment.

dbt v2 sends anonymous usage stats by default. To opt out, set `DBT_ENGINE_SEND_ANONYMOUS_USAGE_STATS=false` (see `.env.example`).
