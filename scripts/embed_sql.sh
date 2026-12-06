#!/bin/sh
# Write a C header that holds a SQL file as an array of lines, which keeps
# every string literal under the 4095-byte ISO C limit.
# Usage: sh scripts/embed_sql.sh <input.sql> <symbol>
set -eu
input=$1
symbol=$2
printf '/* Generated from %s by scripts/embed_sql.sh. */\n' "$input"
printf 'static const char *const %s[] = {\n' "$symbol"
sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/^/    "/' -e 's/$/\\n",/' "$input"
printf '};\n'
