#!/bin/sh
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
"$DIR/scripts/start.sh" --no-open
"$DIR/scripts/build-mac-app.sh"
open "$DIR/dist/Memory Atlas.app"
