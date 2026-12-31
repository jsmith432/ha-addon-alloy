#!/usr/bin/env bash
# Behavioural test of the generated log pipeline.
#
# tests/test-render.sh pins the generated TEXT. That catches accidental edits
# but says nothing about whether a regex actually matches a real log line —
# and the severity model is where this add-on has repeatedly been wrong. This
# test runs a real Alloy process on the rendered config, pushes real log lines
# through loki.process, and asserts on the labels that come out.
#
# How: the renderer is used unmodified. Its own additional_config escape hatch
# adds a loki.source.api (to inject lines carrying the labels the journal
# relabel rules would have produced) and a loki.echo sink; one sed points the
# pipeline's forward_to at the sink instead of loki.write. The journal source
# is given an empty directory, so it reads nothing.
#
# Requires ALLOY_BIN. Without it the test is skipped, not failed, so the suite
# still runs on a machine without an Alloy binary.
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
RENDERER=${ROOT_DIR}/alloy/rootfs/usr/local/bin/render-alloy-config

if [[ -z "${ALLOY_BIN:-}" ]]; then
    echo "SKIP: ALLOY_BIN is not set; pipeline behaviour was NOT tested"
    exit 0
fi
for tool in jq curl python3; do
    command -v "${tool}" >/dev/null || { echo "FAIL: ${tool} is required" >&2; exit 1; }
done

TMP_DIR=$(mktemp -d)
ALLOY_PID=''
cleanup() {
    if [[ -n "${ALLOY_PID}" ]]; then
        kill "${ALLOY_PID}" 2>/dev/null || true
        wait "${ALLOY_PID}" 2>/dev/null || true
    fi
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

OUT=${TMP_DIR}/alloy.log
failures=0
fail() {
    printf 'FAIL: %s\n' "$1" >&2
    failures=$((failures + 1))
}

read -r PUSH_PORT HTTP_PORT < <(python3 -c '
import socket
socks = [socket.socket() for _ in range(2)]
for s in socks:
    s.bind(("127.0.0.1", 0))
print(*[s.getsockname()[1] for s in socks])
')

mkdir -p "${TMP_DIR}/journal" "${TMP_DIR}/data"

printf -v extra 'loki.source.api "test" {\n  http {\n    listen_address = "127.0.0.1"\n    listen_port    = %s\n  }\n  forward_to = [loki.process.journal.receiver]\n}\n\nloki.echo "out" {}\n' "${PUSH_PORT}"

# parse_python_log_containers deliberately uses the OLD "addon_" spelling while
# the lines below arrive from "app_..." — the renderer must bridge the rename.
jq -n --arg extra "${extra}" '{
  loki_url: "http://127.0.0.1:9/loki/api/v1/push",
  advanced_auth: false,
  parse_ha_log_level: true,
  parse_app_log_level: true,
  parse_python_log_containers: "addon_5c53de3b_esphome|app_core_zwave_js",
  join_indented_lines_containers: "addon_node_app",
  drop_message_regex: "DROP-THIS-[0-9]+",
  additional_config: $extra
}' >"${TMP_DIR}/options.json"

"${RENDERER}" "${TMP_DIR}/options.json" "${TMP_DIR}/config.alloy" "${TMP_DIR}/journal" >/dev/null
grep -Fq 'forward_to = [loki.write.loki.receiver]' "${TMP_DIR}/config.alloy" \
    || { echo "FAIL: generated pipeline no longer forwards to loki.write.loki — update this test" >&2; exit 1; }
sed -i 's|forward_to = \[loki.write.loki.receiver\]|forward_to = [loki.echo.out.receiver]|' "${TMP_DIR}/config.alloy"

# Same flags as the service run script, including a UI path prefix: the
# container HEALTHCHECK relies on /-/ready staying at the root regardless.
"${ALLOY_BIN}" run \
    --server.http.listen-addr="127.0.0.1:${HTTP_PORT}" \
    --server.http.ui-path-prefix=/api/hassio_ingress/test-token \
    --storage.path="${TMP_DIR}/data" \
    --disable-reporting \
    "${TMP_DIR}/config.alloy" >"${OUT}" 2>&1 &
ALLOY_PID=$!

ready=''
for _ in $(seq 1 60); do
    if ready=$(curl -fsS "http://127.0.0.1:${HTTP_PORT}/-/ready" 2>/dev/null); then
        break
    fi
    kill -0 "${ALLOY_PID}" 2>/dev/null || { cat "${OUT}" >&2; echo "FAIL: Alloy exited during startup" >&2; exit 1; }
    sleep 0.5
done
[[ "${ready}" == *"Alloy is ready"* ]] \
    || { cat "${OUT}" >&2; echo "FAIL: /-/ready did not report readiness (got: ${ready})" >&2; exit 1; }

# --- Inject -----------------------------------------------------------------
# Each case: container | fallback level (what journal priority would have set)
# | message. Every message ends in a unique #tag used to find it afterwards.
# A stream's lines are sent in order, one timestamp apart.
ESC=$'\x1b'
CR=$'\r'
# A Node object dump longer than the Python joiner's 256-line cap.
LONG_DUMP=$(for i in $(seq 1 300); do printf 'app_node_app|error|    field%s: true,\n' "${i}"; done)
CASES=$(cat <<CASES_EOF
app_x|error|s6-rc: info: service legacy-services: starting #s6-info
app_x|error|s6-rc: warning: unable to do the thing #s6-warn
app_x|error|s6-rc: fatal: timed out #s6-fatal
app_x|error|/package/admin/s6-overlay/libexec/preinit: info: container permissions: uid=0 #s6-preinit
app_x|error|/run/s6/basedir/scripts/rc.init: warning: defining user bundles is deprecated #s6-rcinit
app_x|error|cont-init: info: running /etc/cont-init.d/00-banner.sh #s6-continit
app_x|error|services-up: info: copying legacy longrun crowdsec #s6-servicesup
app_x|error|fix-attrs: warning: fix-attrs is deprecated #s6-fixattrs
app_x|error|nginx: info: not an s6 program #other-prefix
app_x|info|the call returned error: foo #prose-error
app_x|info|errors were encountered #plural
app_x|error|level=info msg="routine" #kv-info
app_x|error|ts=2026-01-01T00:00:00Z level=warn msg="slow" #kv-warn
app_x|error|level: debug spaced #kv-spaced
app_x|info|level="fatal" msg="dead" #kv-fatal
app_x|info|error: request failed #bare-error
app_x|info|warning: token refresh slow #bare-warning
app_x|error|INFO:     Shutting down #upper-uvicorn
app_x|error|2026-12-18 14:52:12 INFO:     Started server #upper-ts
app_x|info|WARNING:ha_mcp.client:slow response #upper-logger
app_x|error|INFORMATION: not a level #upper-prose
app_x|info|[12:00:01] WARNING: bashio::addon.ingress_port is deprecated #bashio-warn
app_x|error|[12:00:02] INFO: Successfully sent discovery information #bashio-info
hassio_dns|info|[ERROR] plugin/errors: 2 example.local.hass.io. HTTPS: plugin/forward: no next plugin found #br-upper-error
hassio_dns|error|[INFO] 127.0.0.1:53 - 1 "HTTPS IN example.local.hass.io. udp 50 false 512" SERVFAIL #br-upper-info
app_a0d7b954_nodered|info|21 Dec 10:00:00 - [error] [ha-fire-event:watcher] NoConnectionError #br-nodered-error
app_a0d7b954_nodered|error|21 Dec 10:00:01 - [info] [server:Home Assistant] Connecting to http://supervisor/core #br-nodered-info
app_a0d7b954_nodered|info|1 Dec 10:00:02 - [warn] [function:slow] took too long #br-nodered-warn
app_x|error|[homeassistant.core] a logger name is not a level #br-not-level
app_x|error|[audit] another bracketed word that is not a level #br-other-word
app_x|info|the middle of a line has [error] in it #br-mid-line
app_core_ssh|error|Accepted publickey for root from 192.0.2.10 port 59528 ssh2: ED25519 SHA256:abcdef #ssh-accepted
app_core_ssh|error|Disconnected from user root 192.0.2.10 port 59528 #ssh-disconnected
app_core_ssh|error|Received disconnect from 192.0.2.10 port 39532:11: disconnected by user #ssh-received
app_core_ssh|error|Connection closed by 192.0.2.10 port 40000 #ssh-closed
app_core_ssh|error|Received signal 15; terminating. #ssh-terminating
app_core_ssh|error|Failed password for root from 192.0.2.10 port 40001 ssh2 #ssh-failed
app_core_ssh|error|Connection closed by authenticating user root 192.0.2.10 port 40002 [preauth] #ssh-preauth
app_core_ssh|error|Invalid user admin from 192.0.2.10 port 40003 #ssh-invalid
app_a0d7b954_ssh|error|Accepted password for me from 192.0.2.10 port 40004 ssh2 #ssh-community
app_x|error|Accepted publickey for root from 192.0.2.10 port 40005 #ssh-wrong-container
app_builder_abc_alloy|error|#8 1.352 Reading package lists... #build-step
app_builder_abc_alloy|error|#10 ERROR: process "/bin/sh -c false" did not complete successfully: exit code: 1 #build-error
app_builder_abc_alloy|error|ERROR: failed to solve: process did not complete successfully #build-failed
addon_builder_abc_alloy|error|#5 DONE 0.0s #build-old-prefix
app_x|info|Fatal error while loading config: while parsing a block mapping #fatal-error
app_x|info|there was a Fatal error in the middle #fatal-prose
app_0f1cc410_puppet|info|CONSOLE ERR Failed to load resource: net::ERR_FAILED #pup-console-err
app_0f1cc410_puppet|info|PAGE ERROR NetworkError: A network error occurred. #pup-page-error
app_0f1cc410_puppet|info|CONSOLE WAR deprecated API used #pup-console-war
app_0f1cc410_puppet|info|REQUEST-FAILED net::ERR_FAILED https://example.test/font.woff #pup-request-failed
app_0f1cc410_puppet|info|Rendering page took 1200ms #pup-plain
app_x|info|CONSOLE ERR printed by some other container #pup-wrong-container
app_x|info|${ESC}[0m
app_node_app|error|Authentication failed: OPError: expected 200 OK, got: 404 Not Found #node-head
app_node_app|error|    at processResponse (/app/node_modules/openid-client/lib/helpers/process_response.js:41:11)
app_node_app|error|  error: 'expected 200 OK, got: 404 Not Found' #node-mid
app_node_app|error|} #node-tail
app_node_app|error|Attempting OpenID discovery #node-next
app_node_app|error|<ref *1> ClientRequest { #long-head
${LONG_DUMP}
app_node_app|error|} #long-tail
app_node_app|error|No response received from server #long-next
app_core_ssh|error|Accepted publickey for root from 192.0.2.10 port 59529 ssh2 #ssh-cr${CR}
app_x|info|${CR}
app_x|error|[2026/12/24 07:04:43:1234] N: ttyd 1.7.7 (libwebsockets 4.3.3) #lws-notice
app_x|error|[2026/12/24 07:04:44:0001] N:   start command: tmux -u new -A -s homeassistant bash -l #lws-indent
app_x|info|[2026/12/24 07:04:45:0002] E: bind failed #lws-error
app_x|error|[2026/12/24 07:04:46:0003] W: slow client #lws-warn
app_x|error|[2026/12/24 07:04:47:0004] D: chatter #lws-debug
app_x|error|[2026/12/24 07:04:48] N: no fraction, not libwebsockets #lws-plain
app_81f33d0f_ha_mcp|error|╭──────────────────────────────────╮
app_81f33d0f_ha_mcp|error|│          FastMCP 3.0.0           │
app_81f33d0f_ha_mcp|error|╰──────────────────────────────────╯
app_81f33d0f_ha_mcp|error|│ a line that only starts like a box row #mcp-open
app_x|error|│   boxed line in another container    │
app_x|error|[N] not from otbr #otbr-wrong-container
app_x|error|plain line with DROP-THIS-42 inside #dropped
app_x|error|   
app_x|error|2026-12-18 10:00:00.000 INFO (MainThread) [some.app] first line #unlisted-first
app_x|error|  continuation that must stay separate #unlisted-cont
app_d5369777_music_assistant|error|2026-12-18 01:35:10.680 INFO (MainThread) [music_assistant] hello #py-info
app_core_matter_server|error|2026-12-18 01:58:40.219 WARN   Controller Node availability changed #py-warn
app_core_matter_server|error|2026-12-18 01:58:41.000 ERROR  level=info embedded later #py-then-kv
app_core_matter_server|error|2026-12-18 01:58:42.000 NOTICE Controller Node availability changed #py-notice
app_core_matter_server|info|2026-12-18 01:58:43.000 FATAL  Controller cannot continue #py-fatal
app_core_openthread_border_router|error|[N] MeshForwarder-: Failed to send IPv6 UDP msg #otbr-note
app_core_openthread_border_router|error|[W] Mle-----------: something odd #otbr-warn
app_core_openthread_border_router|error|[C] Platform------: broken #otbr-crit
app_core_openthread_border_router|error|[D] Mac-----------: chatter #otbr-debug
app_core_openthread_border_router|error|00:01:02.345 [I] Settings------: saved #otbr-ts-info
app_core_openthread_border_router|error|otbr-web: no bracket here #otbr-nolevel
addon_core_openthread_border_router|error|[N] old container prefix #otbr-old-prefix
homeassistant|error|${ESC}[32m2026-12-18 10:00:01.000 INFO (MainThread) [homeassistant.core] coloured${ESC}[0m #ha-ansi
homeassistant|info|2026-12-18 10:00:02.000 ERROR (MainThread) [homeassistant.core] boom #ha-trace-head
homeassistant|info|Traceback (most recent call last):
homeassistant|info|  File "x.py", line 1, in <module> #ha-trace-tail
app_5c53de3b_esphome|error|2026-12-18 10:00:03.000 INFO (MainThread) [esphome] compiling #esp-head
app_5c53de3b_esphome|error|  more detail #esp-tail
app_core_zwave_js|info|2026-12-19 17:57:55.518 CNTRLR   [Node 010] received frame #zw-head
app_core_zwave_js|info|                                     "nodeId": 10, #zw-tail
CASES_EOF
)

now_ns=$(date +%s%N)
payload=$(jq -Rn --argjson base "${now_ns}" '
  [inputs | select(length > 0) | capture("^(?<c>[^|]*)\\|(?<l>[^|]*)\\|(?<m>.*)$")]
  | to_entries
  | map(.value + {ts: (($base + .key * 1000000) | tostring)})
  | group_by(.c + "|" + .l)
  | map({stream: {container_name: .[0].c, level: .[0].l, journal_priority: .[0].l},
         values: (sort_by(.ts) | map([.ts, .m]))})
  | {streams: .}' <<<"${CASES}")

code=$(curl -sS -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' \
    --data-binary "${payload}" "http://127.0.0.1:${PUSH_PORT}/loki/api/v1/push")
[[ "${code}" == 204 ]] || { echo "FAIL: push returned HTTP ${code}" >&2; exit 1; }

# The multiline stage holds the last record of a stream for max_wait_time (1s).
sleep 4
kill "${ALLOY_PID}" 2>/dev/null || true
wait "${ALLOY_PID}" 2>/dev/null || true
ALLOY_PID=''

ECHOED=${TMP_DIR}/echoed.log
grep -F 'component_id=loki.echo.out' "${OUT}" >"${ECHOED}" || true

# --- Assert -----------------------------------------------------------------
record_for() {
    grep -F -- "$1" "${ECHOED}" || true
}

assert_level() {
    local tag=$1 want=$2 rec n
    rec=$(record_for "${tag}")
    n=$(printf '%s' "${rec}" | grep -c . || true)
    if [[ "${n}" != 1 ]]; then
        fail "${tag}: expected exactly 1 shipped record, found ${n}"
        return
    fi
    [[ "${rec}" == *"level=\\\"${want}\\\""* ]] \
        || fail "${tag}: expected level=${want}, got: $(printf '%s' "${rec}" | grep -o 'labels="{[^}]*}"')"
}

assert_has() {
    local tag=$1 needle=$2 rec
    rec=$(record_for "${tag}")
    [[ "${rec}" == *"${needle}"* ]] || fail "${tag}: record does not contain ${needle}"
}

assert_lacks() {
    local tag=$1 needle=$2 rec
    rec=$(record_for "${tag}")
    [[ "${rec}" != *"${needle}"* ]] || fail "${tag}: record unexpectedly contains ${needle}"
}

assert_absent() {
    [[ -z "$(record_for "$1")" ]] || fail "$1: record should have been dropped but was shipped"
}

# s6-overlay lines (stderr -> journal says error)
assert_level '#s6-info' info
assert_level '#s6-warn' warning
assert_level '#s6-fatal' critical
assert_level '#s6-preinit' info
assert_level '#s6-rcinit' warning
assert_level '#s6-continit' info
assert_level '#s6-servicesup' info
assert_level '#s6-fixattrs' warning
assert_level '#other-prefix' error    # only s6-overlay names may precede the severity

# must not fire on prose
assert_level '#prose-error' info
assert_level '#plural' info

# key/value and bare-prefix forms
assert_level '#kv-info' info
assert_level '#kv-warn' warning
assert_level '#kv-spaced' debug
assert_level '#kv-fatal' critical
assert_level '#bare-error' error
assert_level '#bare-warning' warning

# Python/uvicorn "LEVEL:" prefix
assert_level '#upper-uvicorn' info
assert_level '#upper-ts' info
assert_level '#upper-logger' warning
assert_level '#upper-prose' error
# ...also after bashio's "[HH:MM:SS] " prefix
assert_level '#bashio-warn' warning
assert_level '#bashio-info' info

# a whole level word in brackets at line start: CoreDNS and Node-RED
assert_level '#br-upper-error' error
assert_level '#br-upper-info' info
assert_level '#br-nodered-error' error
assert_level '#br-nodered-info' info
assert_level '#br-nodered-warn' warning
assert_level '#br-not-level' error
assert_level '#br-other-word' error
assert_level '#br-mid-line' info

# sshd session events are routine, in any SSH add-on and nowhere else;
# failed and invalid logins keep the error they arrived with
assert_level '#ssh-accepted' info
assert_level '#ssh-disconnected' info
assert_level '#ssh-received' info
assert_level '#ssh-closed' info
assert_level '#ssh-terminating' info
assert_level '#ssh-community' info
assert_level '#ssh-failed' error
assert_level '#ssh-preauth' error
assert_level '#ssh-invalid' error
assert_level '#ssh-wrong-container' error

# Supervisor image builder: progress is info, a reported ERROR stays error
assert_level '#build-step' info
assert_level '#build-old-prefix' info
assert_level '#build-error' error
assert_level '#build-failed' error

# Python "timestamp LEVEL " prefix applies to ANY container, listed or not
assert_level '#py-info' info
assert_has   '#py-info' 'ha_level=\"INFO\"'
assert_level '#py-warn' warning
assert_has   '#py-warn' 'ha_level=\"WARN\"'
assert_level '#unlisted-first' info
# matter.js severities beyond Python's
assert_level '#py-notice' info
assert_has   '#py-notice' 'ha_level=\"NOTICE\"'
assert_level '#py-fatal' critical
assert_level '#ha-ansi' info
assert_lacks '#ha-ansi' '\x1b'
assert_lacks '#ha-ansi' '[32m'
# documented precedence: an embedded level= overrides the leading severity
assert_level '#py-then-kv' info

# OpenThread Border Router, both container-name generations, nowhere else
assert_level '#otbr-note' info
assert_level '#otbr-warn' warning
assert_level '#otbr-crit' critical
assert_level '#otbr-debug' debug
assert_level '#otbr-ts-info' info
assert_level '#otbr-nolevel' error
assert_level '#otbr-old-prefix' info
assert_level '#otbr-wrong-container' error

# drops
assert_absent '#dropped'
# ...including a line that is empty only once its color codes are stripped
blank=$(grep -c 'entry=" *" ' "${ECHOED}" || true)
[[ "${blank}" == 0 ]] || fail "whitespace-only line was shipped"

# "Fatal error" at line start, nowhere else
assert_level '#fatal-error' critical
assert_level '#fatal-prose' info

# Puppet relays the browser console without a level token
assert_level '#pup-console-err' error
assert_level '#pup-page-error' error
assert_level '#pup-console-war' warning
assert_level '#pup-request-failed' warning
assert_level '#pup-plain' info
assert_level '#pup-wrong-container' info

# join_indented_lines_containers (listed with the old addon_ prefix): indented
# lines and a closing bracket join the head; the next flush-left line does not
assert_level '#node-tail' error
assert_has   '#node-tail' '#node-head'
assert_has   '#node-tail' '#node-mid'
assert_lacks '#node-next' '#node-head'

# ...and a dump longer than 256 lines still arrives as one record
assert_has   '#long-tail' '#long-head'
assert_has   '#long-tail' 'field300: true,'
assert_lacks '#long-next' '#long-tail'

# trailing carriage return is removed; a line holding only a CR is dropped
assert_level '#ssh-cr' info
if grep -F 'component_id=loki.echo.out' "${OUT}" | grep -Fq '\r'; then
    fail "a carriage return was shipped"
fi

# libwebsockets / ttyd level letter
assert_level '#lws-notice' info
assert_level '#lws-indent' info
assert_level '#lws-error' error
assert_level '#lws-warn' warning
assert_level '#lws-debug' debug
assert_level '#lws-plain' error

# FastMCP start banner: box rows are info, only in an mcp container
[[ $(grep -F 'container_name=\"app_81f33d0f_ha_mcp\"' "${ECHOED}" | grep -Fc 'level=\"info\"') == 3 ]] \
    || fail "FastMCP banner rows are not info"
assert_level '#mcp-open' error
grep -F 'boxed line in another container' "${ECHOED}" | grep -Fq 'level=\"error\"' \
    || fail "box row outside an mcp container changed level"

# multiline joining: Core, and a container listed with the old addon_ prefix
assert_level '#ha-trace-tail' error
assert_has   '#ha-trace-tail' '#ha-trace-head'
assert_has   '#ha-trace-tail' 'Traceback (most recent call last):'
assert_level '#esp-tail' info
assert_has   '#esp-tail' '#esp-head'
# Z-Wave JS object dumps (timestamped head, indented continuation)
assert_has   '#zw-tail' '#zw-head'
# ...but never for a container that was not listed
assert_lacks '#unlisted-cont' '#unlisted-first'
assert_level '#unlisted-cont' error

# helper labels must not leak into the shipped stream
if grep -Eq '(app_level|otbr_level|lws_level)=' "${ECHOED}"; then
    fail "internal app_level/otbr_level/lws_level label leaked into shipped records"
fi

if ((failures > 0)); then
    echo "--- shipped records ---" >&2
    sed -E 's/^.*labels=/labels=/; s/ entry_timestamp=.*$//' "${ECHOED}" >&2
    echo "${failures} pipeline check(s) failed" >&2
    exit 1
fi

echo "All pipeline tests passed ($(wc -l <"${ECHOED}") records shipped)"
