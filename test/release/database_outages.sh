#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "usage: $0 IMAGE [OUTAGE...]   an outage is catalogue, jobs, corpora, or several joined by +" >&2
  exit 64
fi

image=$1
shift
outages=("$@")
[ "${#outages[@]}" -gt 0 ] || outages=(catalogue jobs corpora catalogue+jobs)

seconds=${OUTAGE_SECONDS:-60}
return_seconds=${RETURN_SECONDS:-90}
postgres=${POSTGRES_IMAGE:-pgvector/pgvector:pg17}
run=pluteus-outage-$$
app=$run-app
issuer=https://auth.invalid

cleanup() {
  status=$?
  if [ -n "${LOG_FILE:-}" ]; then docker logs "$app" >"$LOG_FILE" 2>&1 || true; fi
  docker rm --force --volumes "$app" "$run-catalogue" "$run-jobs" "$run-corpora" >/dev/null 2>&1 || true
  docker network rm "$run" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT

fail() {
  echo "FAILED: $*" >&2
  docker logs --tail 60 "$app" >&2 || true
  exit 1
}

running() {
  [ "$(docker inspect --format '{{.State.Running}}' "$app")" = true ]
}

ready() {
  docker exec "$run-$1" pg_isready --quiet --host 127.0.0.1 --username postgres
}

page() {
  docker exec "$app" curl --silent --max-time 20 --output /dev/null --write-out '%{http_code}' \
    --header 'Accept: text/html' --header "Cookie: _pluteus_key=$cookie; pluteus_surface=near" \
    http://localhost:4000/everything || true
}

query() {
  docker exec "$run-$1" psql --username postgres --dbname "$1" --tuples-only --no-align --command "$2"
}

reconnected() {
  case $1 in
    jobs) [ "$(query jobs "SELECT count(*) FROM oban_jobs WHERE completed_at > pg_postmaster_start_time()")" -gt 0 ] ;;
    *) [ "$(query "$1" "SELECT count(*) FROM pg_stat_activity WHERE datname = '$1' AND application_name <> 'psql'")" -gt 0 ] ;;
  esac
}

wait_for() {
  local limit=$1 what=$2 deadline
  shift 2
  deadline=$((SECONDS + limit))
  until "$@"; do
    running || fail "the app exited while waiting for $what"
    [ "$SECONDS" -lt "$deadline" ] || fail "$what took more than ${limit}s"
    sleep 1
  done
}

serving() {
  [ "$(page)" = 200 ]
}

docker network create "$run" >/dev/null
for database in catalogue jobs corpora; do
  docker run --detach --name "$run-$database" --network "$run" \
    --env POSTGRES_PASSWORD=postgres --env POSTGRES_DB="$database" "$postgres" >/dev/null
done
for database in catalogue jobs corpora; do
  timeout 60 sh -c "until docker exec $run-$database pg_isready --quiet --host 127.0.0.1 --username postgres; do sleep 1; done"
done

docker run --detach --name "$app" --network "$run" --dns-search . \
  --env DATABASE_URL="ecto://postgres:postgres@$run-catalogue/catalogue" \
  --env JOBS_DATABASE_URL="ecto://postgres:postgres@$run-jobs/jobs" \
  --env CORPUS_DATABASE_URL="ecto://postgres:postgres@$run-corpora/corpora" \
  --env SECRET_KEY_BASE="$(openssl rand -hex 48)" \
  --env APP_PASSWORD_KEY="$(openssl rand -base64 32)" \
  --env PHX_HOST=pluteus.test \
  --env SIDECAR_URL=http://sidecar.invalid:8000 \
  --env OIDC_ISSUER="$issuer" \
  --env OIDC_CLIENT_ID=outage \
  --env OIDC_CLIENT_SECRET=outage \
  "$image" >/dev/null

wait_for 120 "the first start" docker exec "$app" curl --fail --silent --output /dev/null http://localhost:4000/auth/signed-out

cookie=$(docker exec "$app" bin/pluteus eval "
  {:ok, _started} = Application.ensure_all_started(:plug)
  {:ok, _, _} = Ecto.Migrator.with_repo(Pluteus.Repo, fn _ -> Pluteus.Principals.admit(\"$issuer\", \"outage\") end)
  IO.puts(PluteusWeb.Session.minted(%{issuer: \"$issuer\", subject: \"outage\", id_token: \"\"}))
" | tail -n 1)

first=$(page)
[ "$first" = 200 ] || fail "the first signed-in page answered $first"
started=$(docker inspect --format '{{.State.StartedAt}}' "$app")

for outage in "${outages[@]}"; do
  IFS=+ read -r -a databases <<<"$outage"
  since=$(date --utc +%Y-%m-%dT%H:%M:%S.%NZ)
  for database in "${databases[@]}"; do docker stop "$run-$database" >/dev/null; done

  stopped=$SECONDS
  while [ $((SECONDS - stopped)) -lt "$seconds" ]; do
    running || fail "$outage stopped: the app exited after $((SECONDS - stopped))s"
    sleep 1
  done

  during=$(page)
  errors=$(docker logs --since "$since" "$app" 2>&1 | tee "/tmp/$run.log" | grep --count --extended-regexp '\[error\].*(Postgrex|DBConnection)|\*\* \((Postgrex|DBConnection)' || true)
  rm -f "/tmp/$run.log"
  [ "$errors" -gt 0 ] || fail "$outage stopped: no database error was logged"

  for database in "${databases[@]}"; do docker start "$run-$database" >/dev/null; done
  returned=$SECONDS
  for database in "${databases[@]}"; do
    wait_for "$return_seconds" "the $database server" ready "$database"
  done
  wait_for "$return_seconds" "a page after $outage returned" serving
  served=$((SECONDS - returned))
  for database in "${databases[@]}"; do
    wait_for "$return_seconds" "a connection to $database" reconnected "$database"
  done

  [ "$(docker inspect --format '{{.State.StartedAt}}' "$app")" = "$started" ] || fail "$outage stopped: the app restarted"
  echo "ok: $outage stopped ${seconds}s; $errors database errors logged; page answered $during while stopped, 200 within ${served}s of the return"
done
