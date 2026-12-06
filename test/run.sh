#!/bin/sh
# Runs tokenizer, SQL, and expected-error cases against one built artifact.
# Each invocation owns its mutable fixtures; the build workspace is read-only.
set -u
extension=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
root=$(cd "$(dirname "$0")/.." && pwd) || exit 1
duckdb=${DUCKDB:-duckdb}
case $duckdb in
    /*) ;;
    */*) duckdb=$(pwd)/$duckdb ;;
esac
tokenizer=${TOKENIZER_TEST:-build/tokenizer_test}
case $tokenizer in
    /*) ;;
    *) tokenizer=$root/$tokenizer ;;
esac
work=$(mktemp -d "${TMPDIR:-/tmp}/duckclinsemantics-test.XXXXXX") || exit 1
trap 'rm -rf "$work"' 0
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir "$work/build" &&
    cp -R "$root/build/fixtures" "$work/build/fixtures" &&
    cp -R "$root/test" "$work/test" &&
    cp -R "$root/sql" "$work/sql" &&
    cp -R "$root/examples" "$work/examples" || exit 1
cd "$work" || exit 1
failed=0

if "$tokenizer" build/fixtures; then
    echo "ok   test/tokenizer_test.c"
else
    failed=1
fi

session() {
    { printf "LOAD '%s';\n" "$extension"; cat; } | "$duckdb" -unsigned -bail -noheader -list
}

scripts() {
    for script in "$@"; do
        if output=$(session < "$script" 2>&1); then
            echo "ok   $script"
        else
            echo "FAIL $script"
            printf '%s\n' "$output" | tail -5
            failed=1
        fi
    done
}

# Each line of the file is SQL, a tab, and a substring of the expected error.
errors() {
    cases=0
    before=$failed
    while IFS='	' read -r sql expected; do
        case $sql in ''|'#'*) continue ;; esac
        cases=$((cases + 1))
        if output=$(printf '%s\n' "$sql" | session 2>&1); then
            echo "FAIL expected an error: $sql"
            failed=1
        elif ! printf '%s' "$output" | grep -qF -- "$expected"; then
            echo "FAIL wrong error for: $sql"
            printf '  expected: %s\n  got: %s\n' "$expected" "$(printf '%s' "$output" | head -3)"
            failed=1
        fi
    done < "$1"
    [ $failed -eq $before ] && echo "ok   $1 ($cases cases)"
}

scripts test/sql/*.sql
errors test/errors.tsv

# SemanticSQL macros over the fixture, first as an in-memory DuckDB database,
# then as a SQLite file read through the DuckDB sqlite extension when that
# extension is installed.
semsql_fixture() {
    if output=$({ printf '%s\n' "$1"; cat test/semsql/fixture.sql test/semsql/cases.sql; } |
            session 2>&1); then
        echo "ok   test/semsql/cases.sql ($2)"
    else
        echo "FAIL test/semsql/cases.sql ($2)"
        printf '%s\n' "$output" | tail -5
        failed=1
    fi
}
semsql_fixture "ATTACH ':memory:' AS onto;" duckdb
if printf 'LOAD sqlite;\n' | "$duckdb" >/dev/null 2>&1; then
    semsql_fixture "LOAD sqlite; ATTACH '$work/onto.sqlite' AS onto (TYPE sqlite);" sqlite
else
    echo "skip test/semsql/cases.sql (sqlite): the DuckDB sqlite extension is not installed"
fi

# The committed header matches the SQL files of sql/load.list.
if (cd "$root" && sh scripts/embed_sql.sh dcs_sql $(cat "$root/sql/load.list") | cmp -s - src/dcs_sql.h); then
    echo "ok   src/dcs_sql.h matches sql/load.list"
else
    echo "FAIL src/dcs_sql.h is stale; run make src/dcs_sql.h"
    failed=1
fi

# LOAD refuses a file database attached as dcs and skips the macros in a
# read-only instance.
output=$(printf "ATTACH '%s' AS dcs;\nLOAD '%s';\n" "$work/dcs.db" "$extension" |
    "$duckdb" -unsigned -bail 2>&1)
if printf '%s' "$output" | grep -qF 'a database attached as dcs is not in memory'; then
    echo "ok   LOAD with a file database named dcs"
else
    echo "FAIL LOAD with a file database named dcs: $output"
    failed=1
fi
if output=$(printf "LOAD '%s';\nSELECT count(*) FROM duckdb_functions() WHERE database_name = 'dcs';\n" \
        "$extension" | "$duckdb" -unsigned -bail -noheader -list -readonly "$work/dcs.db" 2>&1) &&
        [ "$output" = 0 ]; then
    echo "ok   LOAD in a read-only instance"
else
    echo "FAIL LOAD in a read-only instance: $output"
    failed=1
fi

# The exported TEMP macro statements install and work in a read-only instance.
if printf "LOAD '%s';\nCOPY (SELECT sql || ';' FROM dcs_macro_definitions() ORDER BY install_order) TO '%s' (HEADER false, QUOTE '', ESCAPE '');\n" \
        "$extension" "$work/macros.sql" | "$duckdb" -unsigned -bail >/dev/null 2>&1 &&
    output=$(printf "LOAD '%s';\n.read %s\nSELECT count(*) > 0 AND count(*) = (SELECT count(*) FROM dcs_macro_definitions()) FROM duckdb_functions() WHERE database_name = 'temp' AND function_name LIKE 'dcs_%%';\nSELECT dcs_normalize('A--B');\nSELECT count(*) FROM dcs_text_tokens('a b c');\nCREATE TEMP TABLE al AS SELECT 'N:1' AS node_id, 'b c' AS alias;\nSELECT node_id FROM dcs_annotate('a B  c', 'al');\n" \
        "$extension" "$work/macros.sql" | "$duckdb" -unsigned -bail -noheader -list -readonly "$work/dcs.db" 2>&1) &&
    [ "$(printf '%s' "$output" | tr '\n' '|')" = 'true|a b|3|N:1' ]; then
    echo "ok   TEMP macros from dcs_macro_definitions() in a read-only instance"
else
    echo "FAIL TEMP macros from dcs_macro_definitions() in a read-only instance: $output"
    failed=1
fi

# Cases over the real Mondo SemanticSQL database.
if [ -n "${DCS_SEMSQL_MONDO:-}" ]; then
    if [ -f "$DCS_SEMSQL_MONDO" ]; then
        if output=$({ printf "LOAD sqlite;\nATTACH '%s' AS mondo (TYPE sqlite, READ_ONLY);\n" \
                "$DCS_SEMSQL_MONDO"; cat test/semsql/mondo.sql; } | session 2>&1); then
            echo "ok   test/semsql/mondo.sql"
        else
            echo "FAIL test/semsql/mondo.sql"
            printf '%s\n' "$output" | tail -5
            failed=1
        fi
    else
        echo "FAIL DCS_SEMSQL_MONDO is not a file: $DCS_SEMSQL_MONDO"
        failed=1
    fi
else
    echo "skip test/semsql (set DCS_SEMSQL_MONDO to a Mondo SemanticSQL database)"
fi

# Cases that run a real chat model need its GGUF file.
if [ -n "${DCS_CHOOSE_MODEL:-}" ]; then
    if [ -f "$DCS_CHOOSE_MODEL" ]; then
        scripts test/model/*.sql
        errors test/model/dcs_choose_errors.tsv
    else
        echo "FAIL DCS_CHOOSE_MODEL is not a file: $DCS_CHOOSE_MODEL"
        failed=1
    fi
else
    echo "skip test/model (set DCS_CHOOSE_MODEL to a chat model GGUF)"
fi

# Cases that run a decision model need a GGUF with a decision head.
if [ -n "${DCS_DECIDE_MODEL:-}" ]; then
    if [ -f "$DCS_DECIDE_MODEL" ]; then
        scripts test/decide/*.sql
        errors test/decide/dcs_decide_errors.tsv
    else
        echo "FAIL DCS_DECIDE_MODEL is not a file: $DCS_DECIDE_MODEL"
        failed=1
    fi
else
    echo "skip test/decide (set DCS_DECIDE_MODEL to a decision model GGUF)"
fi

# Ontology joins need the SemanticSQL Mondo database and DuckDB's sqlite
# extension, installed beforehand.
if [ -n "${DCS_MONDO_DB:-}" ]; then
    if [ -f "$DCS_MONDO_DB" ]; then
        for script in test/mondo/*.sql; do
            if output=$({ printf "LOAD sqlite;\nATTACH '%s' AS mondo (TYPE sqlite, READ_ONLY);\n" \
                              "$DCS_MONDO_DB"; cat "$script"; } | session 2>&1); then
                echo "ok   $script"
            else
                echo "FAIL $script"
                printf '%s\n' "$output" | tail -5
                failed=1
            fi
        done
    else
        echo "FAIL DCS_MONDO_DB is not a file: $DCS_MONDO_DB"
        failed=1
    fi
else
    echo "skip test/mondo (set DCS_MONDO_DB to a SemanticSQL mondo.db)"
fi

# The FHIR server test installs ducknng and this extension into a private
# extension directory so that the example script can LOAD them by name.
if [ -n "${DCS_DUCKNNG_EXTENSION:-}" ]; then
    if [ -f "$DCS_DUCKNNG_EXTENSION" ]; then
        ducknng=$(cd "$(dirname "$DCS_DUCKNNG_EXTENSION")" && pwd)/$(basename "$DCS_DUCKNNG_EXTENSION")
        for script in test/ducknng/*.sql; do
            if output=$({ printf "SET extension_directory = '%s';\nINSTALL '%s';\nINSTALL '%s';\n" \
                              "$work/extensions" "$ducknng" "$extension"; cat "$script"; } |
                        timeout 120 "$duckdb" -unsigned -bail -noheader -list 2>&1); then
                echo "ok   $script"
            else
                echo "FAIL $script"
                printf '%s\n' "$output" | tail -5
                failed=1
            fi
        done
    else
        echo "FAIL DCS_DUCKNNG_EXTENSION is not a file: $DCS_DUCKNNG_EXTENSION"
        failed=1
    fi
else
    echo "skip test/ducknng (set DCS_DUCKNNG_EXTENSION to ducknng.duckdb_extension)"
fi
exit $failed
