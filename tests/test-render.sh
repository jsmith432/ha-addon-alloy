#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
RENDERER=${ROOT_DIR}/alloy/rootfs/usr/local/bin/render-alloy-config
TMP_DIR=$(mktemp -d)

cleanup() {
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

assert_contains() {
    local file=$1
    local expected=$2
    grep -Fq -- "${expected}" "${file}" || fail "${file} does not contain: ${expected}"
}

assert_not_contains() {
    local file=$1
    local unexpected=$2
    if grep -Fq -- "${unexpected}" "${file}"; then
        fail "${file} unexpectedly contains: ${unexpected}"
    fi
}

render_case() {
    local name=$1
    local validate=${2:-true}
    local options=${TMP_DIR}/${name}.json
    local output=${TMP_DIR}/${name}.alloy
    local log=${TMP_DIR}/${name}.log

    "${RENDERER}" "${options}" "${output}" /var/log/journal >"${log}" 2>&1
    if [[ "${validate}" == "true" && -n "${ALLOY_BIN:-}" ]]; then
        "${ALLOY_BIN}" validate "${output}"
    fi
}

command -v jq >/dev/null || fail "jq is required"
bash -n "${RENDERER}"

cat >"${TMP_DIR}/plain.json" <<'JSON'
{
  "loki_url": "http://10.0.0.20:3100/loki/api/v1/push",
  "advanced_auth": false,
  "auth_type": "basic",
  "auth_username": "ignored-user",
  "auth_password": "ignored-secret",
  "log_level": "info",
  "journal_priority_as_level": true,
  "parse_ha_log_level": true,
  "parse_app_log_level": true,
  "journal_max_age": "24h"
}
JSON
render_case plain
assert_contains "${TMP_DIR}/plain.alloy" 'url = "http://10.0.0.20:3100/loki/api/v1/push"'
assert_contains "${TMP_DIR}/plain.alloy" 'max_age       = "24h"'
assert_contains "${TMP_DIR}/plain.log" 'authentication: none'
assert_not_contains "${TMP_DIR}/plain.alloy" 'basic_auth'
assert_not_contains "${TMP_DIR}/plain.alloy" 'bearer_token'
assert_not_contains "${TMP_DIR}/plain.alloy" 'ignored-secret'
assert_not_contains "${TMP_DIR}/plain.log" '10.0.0.20'
[[ $(stat -c '%a' "${TMP_DIR}/plain.alloy") == 600 ]] || fail "rendered config is not mode 0600"

ha_line=$(grep -n -m1 '(?P<ha_level>' "${TMP_DIR}/plain.alloy" | cut -d: -f1)
app_line=$(grep -n -m1 '(?P<app_level>' "${TMP_DIR}/plain.alloy" | cut -d: -f1)
strip_line=$(grep -n -m1 'stage.replace' "${TMP_DIR}/plain.alloy" | cut -d: -f1)
multiline_line=$(grep -n -m1 'stage.multiline' "${TMP_DIR}/plain.alloy" | cut -d: -f1)
((ha_line < app_line)) || fail "generic app parsing must run after HA parsing"
((strip_line < ha_line)) || fail "ANSI stripping must run before HA parsing"
((strip_line < multiline_line)) || fail "ANSI stripping must run before multiline joining"
((multiline_line < ha_line)) || fail "multiline joining must run before HA parsing"
assert_contains "${TMP_DIR}/plain.alloy" 'firstline     = "^(?:\\x1b\\[[0-9;]*m)*(?:\\[[^]]+\\]|[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}:[0-9]{2})"'
assert_contains "${TMP_DIR}/plain.alloy" 'max_wait_time = "1s"'
assert_not_contains "${TMP_DIR}/plain.alloy" 'max_wait_time = "3s"'
assert_contains "${TMP_DIR}/plain.alloy" 'expression = "(\\x1b\\[[0-9;]*m)"'
assert_contains "${TMP_DIR}/plain.alloy" 'expression         = "^(?:\\x1b\\[[0-9;]*m)*(?:\\[[^]]+\\]|[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][^ ]+)\\s+'
assert_contains "${TMP_DIR}/plain.alloy" '(?P<ha_level>DEBUG|INFO|NOTICE|WARNING|WARN|ERROR|CRITICAL|FATAL)'
assert_contains "${TMP_DIR}/plain.alloy" '{{ if eq .ha_level \"WARN\" }}warning{{ else if eq .ha_level \"NOTICE\" }}info{{ else if eq .ha_level \"FATAL\" }}critical{{ else }}{{ ToLower .ha_level }}{{ end }}'
# Severity parsing is not scoped to a container list; only multiline joining is
assert_contains "${TMP_DIR}/plain.alloy" 'selector = "{ha_level=~\".+\"}"'
[[ $(grep -Fc 'selector = "{container_name=~\"homeassistant|hassio_supervisor\"}"' "${TMP_DIR}/plain.alloy") == 1 ]] \
    || fail "the Core/Supervisor container selector must scope the multiline stage only"
assert_not_contains "${TMP_DIR}/plain.alloy" '|= \" ERROR \"'
assert_contains "${TMP_DIR}/plain.alloy" 'target_label  = "journal_priority"'
assert_contains "${TMP_DIR}/plain.alloy" 'regex         = "emerg|alert|crit|critical"'
assert_contains "${TMP_DIR}/plain.alloy" 'replacement   = "critical"'
assert_contains "${TMP_DIR}/plain.alloy" 'regex         = "err|error"'
# shellcheck disable=SC2016  # $l is a Go template variable, matched literally
assert_contains "${TMP_DIR}/plain.alloy" 'else if or (eq $l \"warn\") (eq $l \"warning\") }}warning'
assert_contains "${TMP_DIR}/plain.alloy" 'else }}critical{{ end }}'

# App-level regexes, pinned exactly. What they do and do not match is asserted
# behaviourally, against a running Alloy, in tests/test-pipeline.sh — this only
# guards against an unintended edit of the text.
assert_contains "${TMP_DIR}/plain.alloy" 'expression         = "(?:(?:^|[\\s,])level[=:]\\s*\"?|^(?:(?:[^\\s:]*s6[-/][^\\s:]*|cont-init|cont-finish|services-up|fix-attrs): )?)(?P<app_level>trace|debug|info|warn|warning|error|fatal|panic)\"?(?:[\\s,]|:\\s|$)"'
assert_contains "${TMP_DIR}/plain.alloy" 'expression         = "^(?:[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9:.,]+\\s+|\\[[0-9:]+\\]\\s+)?(?P<app_level>TRACE|DEBUG|INFO|NOTICE|WARNING|WARN|ERROR|CRITICAL|FATAL):"'
assert_contains "${TMP_DIR}/plain.alloy" 'expression         = "^(?:[0-9]{1,2} [A-Z][a-z]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} - )?\\[(?P<app_level>(?i:trace|debug|info|notice|warn|warning|error|fatal|critical|panic))\\]\\s"'
# shellcheck disable=SC2016
assert_contains "${TMP_DIR}/plain.alloy" 'else if or (eq $l \"info\") (eq $l \"notice\") }}info'
assert_contains "${TMP_DIR}/plain.alloy" 'selector = "{container_name=~\"(addon|app)_builder_.+\"}"'
assert_contains "${TMP_DIR}/plain.alloy" 'selector = "{container_name=~\".*ssh.*\"} |~ \"^(Accepted [a-z-]+ for |Disconnected from user |Received disconnect from [^ ]+ port [0-9]+:11: |Connection closed by [0-9a-fA-F.:]+ port |Server listening on |Received signal [0-9]+; terminating)\""'
# kernel audit records have no journal priority; they get a default level, and
# it sits before the priority rules so a real priority still wins
audit_line=$(grep -n -m1 'regex         = "audit"' "${TMP_DIR}/plain.alloy" | cut -d: -f1)
crit_line=$(grep -n -m1 'regex         = "emerg|alert|crit|critical"' "${TMP_DIR}/plain.alloy" | cut -d: -f1)
[[ -n "${audit_line}" && -n "${crit_line}" && "${audit_line}" -lt "${crit_line}" ]] \
    || { echo "FAIL: audit default level must be rendered before the journal priority rules" >&2; exit 1; }
assert_contains "${TMP_DIR}/plain.alloy" 'selector = "{container_name=~\"(addon|app)_core_openthread_border_router\"}"'
assert_contains "${TMP_DIR}/plain.alloy" 'expression         = "^(?:[0-9:.]+ )?\\[(?P<otbr_level>[CWNID])\\] "'

for journal_priority in true false; do
    for parse_ha in true false; do
        for parse_app in true false; do
            name="matrix-${journal_priority}-${parse_ha}-${parse_app}"
            jq -n \
                --argjson journal_priority "${journal_priority}" \
                --argjson parse_ha "${parse_ha}" \
                --argjson parse_app "${parse_app}" \
                '{
                  loki_url: "http://loki.local:3100/loki/api/v1/push",
                  advanced_auth: false,
                  journal_priority_as_level: $journal_priority,
                  parse_ha_log_level: $parse_ha,
                  parse_app_log_level: $parse_app
                }' >"${TMP_DIR}/${name}.json"
            render_case "${name}"
        done
    done
done
assert_not_contains "${TMP_DIR}/matrix-false-false-false.alloy" 'target_label  = "journal_priority"'
assert_not_contains "${TMP_DIR}/matrix-false-false-false.alloy" '(?P<ha_level>'
assert_not_contains "${TMP_DIR}/matrix-false-false-false.alloy" '(?P<app_level>'
assert_not_contains "${TMP_DIR}/matrix-false-false-false.alloy" '(?P<otbr_level>'
assert_not_contains "${TMP_DIR}/matrix-false-false-false.alloy" 'regex         = "audit"'
assert_not_contains "${TMP_DIR}/matrix-false-false-false.alloy" '_builder_'
assert_not_contains "${TMP_DIR}/matrix-false-false-false.alloy" 'ssh'
assert_not_contains "${TMP_DIR}/matrix-false-false-false.alloy" 'puppet'
assert_not_contains "${TMP_DIR}/matrix-false-false-false.alloy" 'lws_level'
assert_not_contains "${TMP_DIR}/matrix-false-false-false.alloy" 'mcp'

cat >"${TMP_DIR}/no-strip.json" <<'JSON'
{
  "loki_url": "http://loki.local:3100/loki/api/v1/push",
  "advanced_auth": false,
  "strip_ansi_colors": false
}
JSON
render_case no-strip
assert_not_contains "${TMP_DIR}/no-strip.alloy" 'expression = "(\\x1b'
# the carriage-return strip does not depend on the option
assert_contains "${TMP_DIR}/no-strip.alloy" 'expression = "(\\r+)$"'

cat >"${TMP_DIR}/no-multiline.json" <<'JSON'
{
  "loki_url": "http://loki.local:3100/loki/api/v1/push",
  "advanced_auth": false,
  "multiline_python_logs": false
}
JSON
render_case no-multiline
assert_not_contains "${TMP_DIR}/no-multiline.alloy" 'stage.multiline'

# The blank-line drop must run after the ANSI strip, or a line holding only
# color codes is shipped as an empty message.
strip_line=$(grep -n 'stage.replace' "${TMP_DIR}/plain.alloy" | head -n 1 | cut -d: -f1)
blank_line=$(grep -n 'stage.drop' "${TMP_DIR}/plain.alloy" | head -n 1 | cut -d: -f1)
((strip_line < blank_line)) || fail "blank-line drop must come after the ANSI strip"

# No indented-line joining unless containers are listed
assert_not_contains "${TMP_DIR}/plain.alloy" 'firstline     = "^[^\\s})\\]]"'
assert_contains "${TMP_DIR}/plain.alloy" 'expression         = "^(?P<app_level>[Ff]atal) error[: ]"'
assert_contains "${TMP_DIR}/plain.alloy" '(?P<lws_level>[EWNIDU]): "'
assert_contains "${TMP_DIR}/plain.alloy" 'selector = "{container_name=~\".*mcp.*\"} |~ \"^[╭│╰].*[╮│╯]$\""'
assert_contains "${TMP_DIR}/plain.alloy" 'selector = "{container_name=~\".*puppet.*\"} |~ \"^(CONSOLE ERR|PAGE ERROR) \""'
assert_contains "${TMP_DIR}/plain.alloy" 'selector = "{container_name=~\".*puppet.*\"} |~ \"^(CONSOLE WAR|REQUEST-FAILED) \""'

cat >"${TMP_DIR}/indent-join.json" <<'JSON'
{
  "loki_url": "http://loki.local:3100/loki/api/v1/push",
  "advanced_auth": false,
  "join_indented_lines_containers": "addon_020296af_onstar2mqtt.*|my_node_app"
}
JSON
render_case indent-join
assert_contains "${TMP_DIR}/indent-join.alloy" 'selector = "{container_name=~\"(?:addon|app)_020296af_onstar2mqtt.*|my_node_app\"}"'
assert_contains "${TMP_DIR}/indent-join.alloy" 'firstline     = "^[^\\s})\\]]"'
assert_contains "${TMP_DIR}/indent-join.alloy" 'max_lines     = 1024'

cat >"${TMP_DIR}/indent-invalid.json" <<'JSON'
{
  "loki_url": "http://loki.local:3100/loki/api/v1/push",
  "advanced_auth": false,
  "join_indented_lines_containers": "bad\"container"
}
JSON
if "${RENDERER}" "${TMP_DIR}/indent-invalid.json" "${TMP_DIR}/indent-invalid.alloy" /var/log/journal >"${TMP_DIR}/indent-invalid.log" 2>&1; then
    fail "join_indented_lines_containers with a quote was accepted"
fi
assert_contains "${TMP_DIR}/indent-invalid.log" 'join_indented_lines_containers may only contain'

# drop_message_regex is absent by default: only the blank-line drop exists
[[ $(grep -Fc 'stage.drop' "${TMP_DIR}/plain.alloy") == 1 ]] \
    || fail "default config must contain exactly one stage.drop (blank-line filter)"

cat >"${TMP_DIR}/drop-regex.json" <<'JSON'
{
  "loki_url": "http://loki.local:3100/loki/api/v1/push",
  "advanced_auth": false,
  "drop_message_regex": "Unable to (create object|register device interface) |proctitle=2F63726F"
}
JSON
render_case drop-regex
assert_contains "${TMP_DIR}/drop-regex.alloy" 'expression = "Unable to (create object|register device interface) |proctitle=2F63726F"'
[[ $(grep -Fc 'stage.drop' "${TMP_DIR}/drop-regex.alloy") == 2 ]] \
    || fail "drop_message_regex must add a second stage.drop"
drop_line=$(grep -n 'proctitle=2F63726F' "${TMP_DIR}/drop-regex.alloy" | cut -d: -f1)
strip_line=$(grep -n -m1 'stage.replace' "${TMP_DIR}/drop-regex.alloy" | cut -d: -f1)
multiline_line=$(grep -n -m1 'stage.multiline' "${TMP_DIR}/drop-regex.alloy" | cut -d: -f1)
((strip_line < drop_line)) || fail "user drop must run after ANSI stripping"
((drop_line < multiline_line)) || fail "user drop must run before multiline joining"

# Quotes and backslashes in the regex must be escaped, not break the config
cat >"${TMP_DIR}/drop-escape.json" <<'JSON'
{
  "loki_url": "http://loki.local:3100/loki/api/v1/push",
  "advanced_auth": false,
  "drop_message_regex": "said \"hi\" \\d+ times$"
}
JSON
render_case drop-escape
assert_contains "${TMP_DIR}/drop-escape.alloy" 'expression = "said \"hi\" \\d+ times$"'

cat >"${TMP_DIR}/python-extra.json" <<'JSON'
{
  "loki_url": "http://loki.local:3100/loki/api/v1/push",
  "advanced_auth": false,
  "parse_ha_log_level": true,
  "parse_python_log_containers": "addon_5c53de3b_esphome|addon_core_matter_server"
}
JSON
render_case python-extra
# Supervisor renamed add-on containers addon_<slug> -> app_<slug>; a value
# written with either prefix must match both, or it silently matches nothing.
python_extra_selector='selector = "{container_name=~\"homeassistant|hassio_supervisor|(?:addon|app)_5c53de3b_esphome|(?:addon|app)_core_matter_server\"}"'
assert_contains "${TMP_DIR}/python-extra.alloy" "${python_extra_selector}"
# The extended selector scopes the multiline stage only
[[ $(grep -Fc "${python_extra_selector}" "${TMP_DIR}/python-extra.alloy") == 1 ]] \
    || fail "extended python selector must appear exactly once, on the multiline stage"

cat >"${TMP_DIR}/python-app-prefix.json" <<'JSON'
{
  "loki_url": "http://loki.local:3100/loki/api/v1/push",
  "advanced_auth": false,
  "parse_python_log_containers": "app_d5369777_music_assistant|my_app_server|.*_esphome"
}
JSON
render_case python-app-prefix
# app_ at a token boundary is widened; "app_" inside another name is left alone
assert_contains "${TMP_DIR}/python-app-prefix.alloy" 'hassio_supervisor|(?:addon|app)_d5369777_music_assistant|my_app_server|.*_esphome\"}"'

cat >"${TMP_DIR}/python-invalid.json" <<'JSON'
{
  "loki_url": "http://loki.local:3100/loki/api/v1/push",
  "advanced_auth": false,
  "parse_ha_log_level": true,
  "parse_python_log_containers": "bad\"container"
}
JSON
if "${RENDERER}" "${TMP_DIR}/python-invalid.json" "${TMP_DIR}/python-invalid.alloy" /var/log/journal >"${TMP_DIR}/python-invalid.log" 2>&1; then
    fail "parse_python_log_containers with a quote was accepted"
fi
assert_contains "${TMP_DIR}/python-invalid.log" 'parse_python_log_containers may only contain'

cat >"${TMP_DIR}/basic.json" <<'JSON'
{
  "loki_url": "https://logs.example.test/loki/api/v1/push",
  "advanced_auth": true,
  "auth_type": "basic",
  "auth_username": "user\"name",
  "auth_password": "p@ss\\word",
  "parse_ha_log_level": false,
  "parse_app_log_level": true
}
JSON
render_case basic
assert_contains "${TMP_DIR}/basic.alloy" 'basic_auth {'
assert_contains "${TMP_DIR}/basic.alloy" 'username = "user\"name"'
assert_contains "${TMP_DIR}/basic.alloy" 'password = "p@ss\\word"'
assert_contains "${TMP_DIR}/basic.log" 'authentication: basic'
assert_not_contains "${TMP_DIR}/basic.log" 'p@ss'
assert_not_contains "${TMP_DIR}/basic.log" 'logs.example.test'

cat >"${TMP_DIR}/bearer.json" <<'JSON'
{
  "loki_url": "https://gateway.example.test/loki/api/v1/push",
  "advanced_auth": true,
  "auth_type": "bearer",
  "bearer_token": "token-value",
  "tenant_id": "home-lab",
  "parse_ha_log_level": false,
  "parse_app_log_level": false
}
JSON
render_case bearer
assert_contains "${TMP_DIR}/bearer.alloy" 'bearer_token = "token-value"'
assert_contains "${TMP_DIR}/bearer.alloy" 'tenant_id = "home-lab"'
assert_contains "${TMP_DIR}/bearer.log" 'authentication: bearer'
assert_not_contains "${TMP_DIR}/bearer.log" 'token-value'
assert_not_contains "${TMP_DIR}/bearer.log" 'gateway.example.test'

ca_pem=$(awk '/BEGIN CERTIFICATE/{found=1} found{print} /END CERTIFICATE/{if(found) exit}' /etc/ssl/certs/ca-certificates.crt)
jq -n --arg ca_pem "${ca_pem}" '{
  loki_url: "https://loki.example.test/loki/api/v1/push",
  advanced_auth: true,
  auth_type: "bearer",
  bearer_token: "token-value",
  tls_ca_pem: $ca_pem
}' >"${TMP_DIR}/custom-ca.json"
render_case custom-ca
assert_contains "${TMP_DIR}/custom-ca.alloy" 'tls_config {'
assert_contains "${TMP_DIR}/custom-ca.alloy" 'ca_pem = "-----BEGIN CERTIFICATE-----\n'

cat >"${TMP_DIR}/additional.json" <<'JSON'
{
  "loki_url": "http://loki.local:3100/loki/api/v1/push",
  "advanced_auth": false,
  "additional_config": "// custom marker\nlogging { format = \"json\" }"
}
JSON
render_case additional false
assert_contains "${TMP_DIR}/additional.alloy" '// --- Additional user config ---'
assert_contains "${TMP_DIR}/additional.alloy" '// custom marker'

cat >"${TMP_DIR}/missing-basic.json" <<'JSON'
{
  "loki_url": "https://logs.example.test/loki/api/v1/push",
  "advanced_auth": true,
  "auth_type": "basic",
  "auth_username": "user"
}
JSON
if "${RENDERER}" "${TMP_DIR}/missing-basic.json" "${TMP_DIR}/missing-basic.alloy" /var/log/journal >"${TMP_DIR}/missing-basic.log" 2>&1; then
    fail "incomplete Basic authentication was accepted"
fi
assert_contains "${TMP_DIR}/missing-basic.log" 'requires auth_username and auth_password'

cat >"${TMP_DIR}/missing-bearer.json" <<'JSON'
{
  "loki_url": "https://logs.example.test/loki/api/v1/push",
  "advanced_auth": true,
  "auth_type": "bearer"
}
JSON
if "${RENDERER}" "${TMP_DIR}/missing-bearer.json" "${TMP_DIR}/missing-bearer.alloy" /var/log/journal >"${TMP_DIR}/missing-bearer.log" 2>&1; then
    fail "incomplete bearer authentication was accepted"
fi
assert_contains "${TMP_DIR}/missing-bearer.log" 'requires bearer_token'

for bad_age in "0h" "0" "0h0m" "-5h"; do
    jq -n --arg age "${bad_age}" '{
      loki_url: "http://loki.local:3100/loki/api/v1/push",
      advanced_auth: false,
      journal_max_age: $age
    }' >"${TMP_DIR}/bad-age.json"
    if "${RENDERER}" "${TMP_DIR}/bad-age.json" "${TMP_DIR}/bad-age.alloy" /var/log/journal >"${TMP_DIR}/bad-age.log" 2>&1; then
        fail "journal_max_age '${bad_age}' was accepted"
    fi
    assert_contains "${TMP_DIR}/bad-age.log" 'journal_max_age must be a positive duration'
done

# Fractional durations with a leading zero are valid and must not be rejected
cat >"${TMP_DIR}/frac-age.json" <<'JSON'
{
  "loki_url": "http://loki.local:3100/loki/api/v1/push",
  "advanced_auth": false,
  "journal_max_age": "0.5h"
}
JSON
render_case frac-age
assert_contains "${TMP_DIR}/frac-age.alloy" 'max_age       = "0.5h"'

cat >"${TMP_DIR}/missing-url.json" <<'JSON'
{
  "advanced_auth": false
}
JSON
if "${RENDERER}" "${TMP_DIR}/missing-url.json" "${TMP_DIR}/missing-url.alloy" /var/log/journal >"${TMP_DIR}/missing-url.log" 2>&1; then
    fail "missing loki_url was accepted"
fi
assert_contains "${TMP_DIR}/missing-url.log" 'loki_url must be configured'

printf 'All render tests passed\n'
