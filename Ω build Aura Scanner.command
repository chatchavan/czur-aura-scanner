#!/usr/bin/env bash
# Double-click to build "build/Aura Scanner.app" and open it.
cd "$(dirname "$0")" || exit 1
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:$PATH"

if scripts/build-app.sh run "$@"; then
  echo
  echo "Done: $(pwd)/build/Aura Scanner.app"
  status=0
else
  echo
  echo "Build FAILED (see the messages above)."
  status=1
fi
exit $status
