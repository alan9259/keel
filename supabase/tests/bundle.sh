#!/bin/sh
# Prints one SQL script that runs Keel's pgTAP tests and rolls everything back. Pipe it to
# node/pgtap.mjs (a direct connection to dev), or send it through the Supabase connection, which
# returns the script's last result: the TAP lines from runtests. See supabase/README.md.
#
#   supabase/tests/bundle.sh                     the tests, against the schema dev has
#   supabase/tests/bundle.sh --with-migrations   every migration first, then the tests: checks the
#                                                migrations from an empty schema without keeping them
#   supabase/tests/bundle.sh --only '^test_schema'   just the tests whose names match
set -eu
here=$(cd "$(dirname "$0")" && pwd)
migrations=no
pattern='^test_'
while [ $# -gt 0 ]; do
  case "$1" in
    --with-migrations) migrations=yes ;;
    --only) shift; pattern="$1" ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

echo 'begin;'
if [ "$migrations" = yes ]; then
  echo "set local keel_tests.fresh_schema = 'on';"
  for f in "$here"/../migrations/*.sql; do
    [ -e "$f" ] || continue
    printf -- '-- %s\n' "migrations/$(basename "$f")"
    cat "$f"
    echo
  done
fi
for f in "$here"/[0-9]*.sql; do
  printf -- '-- %s\n' "tests/$(basename "$f")"
  cat "$f"
  echo
done
printf "select * from runtests('keel_tests'::name, '%s');\n" "$pattern"
echo 'rollback;'
