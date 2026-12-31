#!/bin/sh
# Image entrypoint: run dbt with the given arguments. If a plain `build` (no other
# arguments) succeeds and DBT_STATE_BUCKET is set, publish target/manifest.json as
# the prod state that Slim CI compares pull requests against.
set -u

# This shell is the container's main process, so it has to pass stop signals on:
# otherwise a cancelled or timed-out job would kill dbt without a clean shutdown.
dbt "$@" &
pid=$!
trap 'kill -TERM "$pid" 2>/dev/null' TERM INT

# A trapped signal interrupts `wait`, so keep waiting until dbt has really exited.
wait "$pid"
status=$?
while kill -0 "$pid" 2>/dev/null; do
    wait "$pid"
    status=$?
done
trap - TERM INT

# The manifest always describes the whole project, so a partial build (`--select`) or
# another target must not publish it: Slim CI would take undeployed models for deployed.
if [ "$status" -eq 0 ] && [ -n "${DBT_STATE_BUCKET:-}" ] && [ "$*" = "build" ]; then
    # A failed upload fails the job, so stale CI state doesn't go unnoticed.
    python /app/scripts/upload_state.py "$DBT_STATE_BUCKET" target/manifest.json || exit 1
fi

exit "$status"
