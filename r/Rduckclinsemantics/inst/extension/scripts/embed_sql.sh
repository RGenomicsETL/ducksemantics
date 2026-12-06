#!/bin/sh
# Write a C header that holds SQL files, in the order given, as one array of
# lines, which keeps every string literal under the 4095-byte ISO C limit.
# Usage: sh scripts/embed_sql.sh <symbol> <file.sql>...
set -eu
symbol=$1
shift
printf '/* Generated from %s by scripts/embed_sql.sh. */\n' "$*"
printf 'static const char *const %s[] = {\n' "$symbol"
sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/^/    "/' -e 's/$/\\n",/' "$@"
printf '};\n'
