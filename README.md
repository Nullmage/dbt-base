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
| `DBT_TARGET` | Active target | `dev` |
| `DBT_KEYFILE` | Service-account key (prod target only) | – |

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

## CI

GitHub Actions ([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs a `check` job on every PR and every push to `main`. The job runs `uv sync --locked`, `dbt deps`, all pre-commit hooks and `dbt parse`. `main` is protected and needs `check` to pass before a PR can merge. Dependabot opens weekly updates for uv, pre-commit and GitHub Actions.

## License and telemetry

The `dbt` v2 package is free to use under the proprietary [dbt Product License Agreement](https://www.getdbt.com/dbt-product-license-agreement). `dbt-oss` is the Apache-2.0 build, without the linter and language server. The two can't be installed in the same environment.

dbt v2 sends anonymous usage stats by default. To opt out, set `DBT_ENGINE_SEND_ANONYMOUS_USAGE_STATS=false` (see `.env.example`).
