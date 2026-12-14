#!/usr/bin/env bash
# Runs every browser test against the repo's index.html. Exits non-zero if any check fails.
# Needs Python 3 with Playwright: pip install playwright && playwright install chromium
cd "$(dirname "$0")" || exit 1
status=0
for t in test_entry.py test_autofill.py test_lost_one.py test_reset.py test_lobby.py test_overview.py test_history.py test_tap.py; do
  echo "== $t"
  python3 "$t" "$@" || status=1
done
[ $status -eq 0 ] && echo "ALL BROWSER TESTS PASSED" || echo "SOME BROWSER TESTS FAILED"
exit $status
