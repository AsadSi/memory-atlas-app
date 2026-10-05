#!/bin/sh
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
"$DIR/start.sh" --no-open
"$DIR/build-mac-app.sh"
open "$DIR/dist/Memory Atlas.app"
