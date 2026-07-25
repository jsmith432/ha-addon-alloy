#!/usr/bin/env bash
# Documentation consistency checks.
#
# Option documentation is duplicated across three surfaces that have no
# mechanical link to each other:
#
#   README.md                   - repo landing page
#   alloy/DOCS.md               - the add-on's own docs tab in Home Assistant
#   alloy/translations/en.yaml  - the option labels in the HA config UI
#
# Nothing makes that duplication discoverable, so an option added in one place
# is easily missed in the others.
#
# SCOPE, deliberately narrow: this asserts an option NAME is present in each
# surface, and that a version bump carries a changelog entry. It does NOT
# verify the surrounding prose is current — during 1.5.2 the README already
# mentioned parse_app_log_level while its example list was out of date, and
# this check would have passed. Catching that needs review, not grep. What is
# mechanically checkable is checked here; the rest is a human judgement.
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CONFIG="${ROOT_DIR}/alloy/config.yaml"
CHANGELOG="${ROOT_DIR}/alloy/CHANGELOG.md"

DOC_SURFACES=(
    "README.md"
    "alloy/DOCS.md"
    "alloy/translations/en.yaml"
)

failures=0
fail() {
    echo "FAIL: $*" >&2
    failures=$((failures + 1))
}

# --- 1. A version bump must come with a changelog entry -------------------
version=$(sed -n 's/^version: *"\(.*\)"$/\1/p' "${CONFIG}")
if [[ -z "${version}" ]]; then
    fail "could not parse version from alloy/config.yaml"
elif ! grep -q "^## ${version} " "${CHANGELOG}"; then
    fail "alloy/config.yaml is ${version} but alloy/CHANGELOG.md has no '## ${version}' heading"
fi

# --- 2. Every schema option must appear in every doc surface --------------
mapfile -t keys < <(
    awk '/^schema:/ {inschema = 1; next}
         /^[^ ]/    {inschema = 0}
         inschema && /^  [a-z_]+:/ {sub(/:.*/, ""); gsub(/ /, ""); print}' "${CONFIG}"
)

if [[ ${#keys[@]} -eq 0 ]]; then
    fail "parsed zero options out of alloy/config.yaml schema — check the parser"
fi

# -w matters: without it, a renamed option still matches as a substring of its
# own successor (parse_app_log_level would be "found" inside
# parse_app_log_level_v2), so the check would pass on exactly the drift it is
# meant to catch. Underscores are word constituents, so -w rejects that.
for surface in "${DOC_SURFACES[@]}"; do
    for key in "${keys[@]}"; do
        grep -qw -- "${key}" "${ROOT_DIR}/${surface}" \
            || fail "option '${key}' is in config.yaml schema but undocumented in ${surface}"
    done
done

if ((failures > 0)); then
    echo "${failures} documentation check(s) failed" >&2
    exit 1
fi

echo "All documentation checks passed (${#keys[@]} options across ${#DOC_SURFACES[@]} surfaces)"
