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
