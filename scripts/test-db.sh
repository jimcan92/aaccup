#!/usr/bin/env bash
# Database security tests: applies every migration to a throwaway Postgres and checks what each
# role can and cannot do. Usage: bash scripts/test-db.sh   (VERBOSE=1 lists every check)
#
# Never touches an existing database: it starts its own cluster in a new temp directory, on a
# unix socket only, and removes both at the end.
set -euo pipefail

BIN=${POSTGRES_BIN:-/usr/lib/postgresql/16/bin}
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TESTS=$ROOT/tests/db
MAX_JOBS=4

# No inherited connection settings: host, service, password file, options.
for name in ${!PG@}; do unset "$name"; done

started=$(date +%s%N)
elapsed() { awk -v ns=$(($(date +%s%N) - started)) 'BEGIN { printf "%.1fs", ns / 1e9 }'; }

# /tmp, not TMPDIR: a unix socket path has a length limit.
WORK=$(mktemp -d /tmp/aaccup-db-test.XXXXXXXX)
cleanup() {
	trap - EXIT INT TERM
	[ -f "$WORK/data/postmaster.pid" ] && "$BIN/pg_ctl" -D "$WORK/data" -m immediate -w stop >/dev/null 2>&1 || true
	rm -rf -- "$WORK"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

export PGHOST=$WORK PGPORT=5432 PGPASSFILE=$WORK/no-password-file PGOPTIONS='-c client_min_messages=warning'

"$BIN/initdb" -D "$WORK/data" -U supabase_admin -A trust -E UTF8 --locale=C.UTF-8 --no-sync >"$WORK/initdb.log" 2>&1 || {
	cat "$WORK/initdb.log"
	exit 1
}
"$BIN/pg_ctl" -D "$WORK/data" -l "$WORK/server.log" -w start \
	-o "-c listen_addresses='' -c unix_socket_directories='$WORK' -c fsync=off -c synchronous_commit=off -c full_page_writes=off -c shared_buffers=64MB -c max_connections=20 -c autovacuum=off" >/dev/null || {
	cat "$WORK/server.log"
	exit 1
}
echo "cluster ready ($(elapsed))"

run_sql() { # user database file [psql options]
	local user=$1 database=$2 file=$3
	shift 3
	"$BIN/psql" -X -q -At -v ON_ERROR_STOP=1 -U "$user" -d "$database" "$@" -f "$file"
}
clone() { "$BIN/createdb" -U supabase_admin -O postgres -T "$1" "$2"; }
migrate() { run_sql postgres "$1" "$2" >/dev/null || { echo "migration failed: ${2##*/}"; exit 1; }; }

# Three stages: "app" before the hardening, "middle" with the older app still deployed, "final".
run_sql supabase_admin postgres "$TESTS/bootstrap.sql" >/dev/null
run_sql supabase_admin app "$TESTS/helpers.sql" >/dev/null

count=0
stage=app
for file in "$ROOT"/supabase/migrations/*.sql; do
	version=${file##*/}
	version=${version%%_*}
	if [ "$stage" = app ] && [ "$version" -ge 202612130001 ]; then
		run_sql supabase_admin app "$TESTS/seed.sql" >/dev/null
		clone app middle
		stage=middle
	fi
	if [ "$stage" = middle ] && [ "$version" -ge 202612220002 ]; then
		clone middle final
		stage=final
	fi
	migrate "$stage" "$file"
	count=$((count + 1))
	case $version in
		# These say "safe to rerun", so run them again.
		202612130001 | 202612220001 | 202612220002)
			migrate "$stage" "$file"
			echo "applied twice: ${file##*/}"
			;;
	esac
done
[ "$stage" = final ] || { echo "the hardening migrations are missing"; exit 1; }
echo "$count migrations applied ($(elapsed))"

# Each suite gets its own copy of the database, so they can run at the same time.
suite() { # name database file [psql options]
	local name=$1 database=$2 file=$3
	shift 3
	{ clone "$database" "t_$name" && run_sql supabase_admin "t_$name" "$TESTS/$file" "$@"; } \
		>"$WORK/$name.out" 2>"$WORK/$name.err" || echo "stopped early" >"$WORK/$name.failed"
}
suites=()
start() {
	while [ "$(jobs -rp | wc -l)" -ge "$MAX_JOBS" ]; do wait -n || true; done
	suites+=("$1")
	suite "$@" &
}
start attacks_before app attacks.sql -c "set t.mode = 'vulnerable'"
start attacks_final final attacks.sql -c "set t.mode = 'fixed'"
start flows_middle middle flows.sql
start flows_final final flows.sql
start limits final limits.sql
start public final public.sql
start older_app middle older-app.sql
wait

passed=0
failed=0
for name in "${suites[@]}"; do
	# A row may hold more columns before the result.
	sed -n 's/^.*\(PASS|\|FAIL|\)/\1/p' "$WORK/$name.out" >"$WORK/$name.results"
	pass=$(grep -c '^PASS|' "$WORK/$name.results" || true)
	fail=$(grep -c '^FAIL|' "$WORK/$name.results" || true)
	if [ -f "$WORK/$name.failed" ] || [ "$pass" -eq 0 ]; then
		fail=$((fail + 1))
		echo "FAIL|$name stopped early|$(cat "$WORK/$name.err")" >>"$WORK/$name.results"
	fi
	printf '%-16s %3d passed  %3d failed\n' "$name" "$pass" "$fail"
	if [ "${VERBOSE:-}" ]; then sed 's/^/  /' "$WORK/$name.results"; else sed -n 's/^FAIL|/  FAIL /p' "$WORK/$name.results"; fi
	passed=$((passed + pass))
	failed=$((failed + fail))
done

echo "total: $passed passed, $failed failed ($(elapsed))"
[ "$failed" -eq 0 ]
