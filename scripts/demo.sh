#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
printf '%s\n' 'Screen after a progress update and an alternate screen'
printf 'ICHOR\r\nBuild   0%%\r\033[32mBuild 100%%\033[0m\r\n\033[?1049hTemporary view\033[?1049lReady' |
    build/ichor --cols 24 --rows 3
printf '\n%s\n' 'Agent view • initial snapshot, then one changed row'
build/ichor --cols 24 --rows 3 --session <<'JSON'
{"op":"feed","text":"ICHOR\r\nBuild   0%"}
{"op":"frame"}
{"op":"feed","text":"\r\u001b[32mBuild 100%\u001b[0m"}
{"op":"frame","since":2}
JSON
