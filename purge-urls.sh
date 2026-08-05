#!/usr/bin/env bash

set -Eeuo pipefail

BUNNY_API_KEY="${BUNNY_API_KEY:?Defina BUNNY_API_KEY}"
INPUT_FILE="${1:-urls-purge.txt}"

while IFS= read -r url; do
    [[ -z "$url" ]] && continue

    printf 'Purgando: %s\n' "$url"

curl \
    -4 \
    --fail \
    --silent \
    --show-error \
    --connect-timeout 15 \
    --max-time 60 \
    --retry 3 \
    --retry-delay 5 \
    --retry-connrefused \
    --request POST \
    --header "AccessKey: ${BUNNY_API_KEY}" \
    --get \
    --data-urlencode "url=${url}" \
    --data-urlencode "async=false" \
    --data-urlencode "exactPath=true" \
    'https://api.bunny.net/purge'

    printf '\n'
done < "$INPUT_FILE"
