#!/bin/bash
# Run every test suite. Exit 0 if all pass or skip, 1 if anything failed.
set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
rc=0

for t in test-files.sh test-install.sh test-watchdog.sh selftest.sh; do
    status=0
    "$DIR/$t" || status=$?
    case "$status" in
        0) echo "ok: $t" ;;
        77) echo "skip: $t" ;;
        *)
            echo "FAIL: $t (exit $status)"
            rc=1
            ;;
    esac
done

exit "$rc"
