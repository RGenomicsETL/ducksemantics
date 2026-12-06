#!/bin/sh
# Stage the exact released host used by native distribution tests.
set -eu
platform=${1:-linux_amd64}
case "$platform" in
    linux_amd64)
        asset=duckdb_cli-linux-amd64.zip
        digest=6e89deac1ebbc36eed0291caf8b567b030c7b86ac35998f71854e22b3c5d5e2f ;;
    linux_arm64)
        asset=duckdb_cli-linux-arm64.zip
        digest=c544e92c9b7c31fc53c2139802cabd8e2d1b2b3e3f933117f31611239c1402db ;;
    *) printf 'Unsupported distribution test platform: %s\n' "$platform" >&2; exit 1 ;;
esac
mkdir -p configure/cli
archive=configure/cli.zip
if [ ! -f "$archive" ] || ! printf '%s  %s\n' "$digest" "$archive" | sha256sum -c - >/dev/null 2>&1; then
    curl -fL --retry 3 "https://github.com/duckdb/duckdb/releases/download/v1.5.6/$asset" -o "$archive"
fi
printf '%s  %s\n' "$digest" "$archive" | sha256sum -c -
(cd configure/cli && cmake -E tar xf ../cli.zip)
chmod +x configure/cli/duckdb
configure/cli/duckdb -c 'SELECT version(); PRAGMA platform;'
