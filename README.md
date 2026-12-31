# Grafana Alloy for Home Assistant

[![Home Assistant Add-on](https://img.shields.io/badge/home_assistant-add--on-blue.svg?logo=homeassistant&logoColor=white)](https://github.com/jsmith432/ha-addon-alloy)
![Version](https://img.shields.io/badge/dynamic/yaml?url=https%3A%2F%2Fraw.githubusercontent.com%2Fjsmith432%2Fha-addon-alloy%2Frefs%2Fheads%2Fmain%2Falloy%2Fconfig.yaml&query=%24.version&label=Ver)
![Supports aarch64 Architecture](https://img.shields.io/badge/aarch64-yes-green.svg) ![Supports amd64 Architecture](https://img.shields.io/badge/amd64-yes-green.svg)

[![ci](https://github.com/jsmith432/ha-addon-alloy/actions/workflows/ci.yaml/badge.svg)](https://github.com/jsmith432/ha-addon-alloy/actions/workflows/ci.yaml)
[![release](https://github.com/jsmith432/ha-addon-alloy/actions/workflows/release.yml/badge.svg)](https://github.com/jsmith432/ha-addon-alloy/actions/workflows/release.yml)

Ship Home Assistant OS logs to [Grafana Loki](https://grafana.com/oss/loki/) or another Loki-compatible endpoint, such as [VictoriaLogs](https://victorialogs.com/), using [Grafana Alloy](https://grafana.com/docs/alloy/latest/).

Maintained fork of [ecohash-co/ha-addon-alloy](https://github.com/ecohash-co/ha-addon-alloy) featuring several major improvements:
* **Fully Integrated Ingress UI**: Access the Grafana Alloy web interface securely and directly from the Home Assistant sidebar without needing to expose manual ports.
* **Automated CI/CD Pipelines**: Automated GitHub Actions workflows for robust linting, configuration testing, and semantic version releases.
* **Strict AppArmor Security**: Implements a custom AppArmor profile that heavily restricts system calls, ensuring the container runs with least-privilege access and protecting the host environment.
* **Core Enhancements**: Usage reporting disabled by default, upgraded Alloy versions, whitespace-hardened configurations, and robust log-level normalization options.
* **Tested Against a Real Alloy**: CI pushes real log lines through the generated pipeline in a running Alloy process and asserts on the labels that come out, in addition to validating every generated configuration.

## Why use Grafana Alloy?

[Grafana Alloy](https://grafana.com/docs/alloy/latest/) is the official successor to [Promtail](https://grafana.com/docs/loki/latest/send/promtail/), [Grafana Agent](https://grafana.com/docs/agent/latest/), and [Grafana Agent Flow](https://grafana.com/docs/agent/latest/flow/). It uses a component-based pipeline architecture and has native systemd journal support that works with all journal formats.

## Installation

[![Open your Home Assistant instance and show the add add-on repository dialog with a specific repository URL pre-filled.](https://my.home-assistant.io/badges/supervisor_add_addon_repository.svg)](https://my.home-assistant.io/redirect/supervisor_add_addon_repository/?repository_url=https://github.com/jsmith432/ha-addon-alloy)

1. Open **Settings** > **Add-ons** > **Add-on Store**
2. Click the overflow menu (three dots, top-right) > **Repositories**
3. Paste: `https://github.com/jsmith432/ha-addon-alloy`
4. Click **Add** > **Close**
5. Find **Grafana Alloy** in the store and click **Install**

## Configuration

Example for [VictoriaLogs](https://victorialogs.com):

```yaml
loki_url: "http://[IP_ADDRESS]/insert/loki/api/v1/push"
advanced_auth: false
log_level: info
journal_priority_as_level: true
parse_app_log_level: true
parse_ha_log_level: true
journal_max_age: 7h
```

### `loki_url`

Required. The full Loki-compatible push endpoint. For VictoriaLogs, use `/insert/loki/api/v1/push`.

By default, Alloy sends to this URL without authentication. This is the simplest and recommended mode for a trusted local-LAN Loki or VictoriaLogs endpoint.

### Advanced authentication

Authentication is disabled by default. Set `advanced_auth: true` only when the remote endpoint requires it.

Basic authentication:

```yaml
advanced_auth: true
auth_type: basic
auth_username: "123456"
auth_password: "secret"
```

Bearer authentication:

```yaml
advanced_auth: true
auth_type: bearer
bearer_token: "secret-token"
```

The two authentication types are mutually exclusive. Advanced mode also supports:

- `tenant_id`: optional Loki tenant identifier (`X-Scope-OrgID`)
- `tls_ca_pem`: optional PEM-encoded CA certificate for a private HTTPS endpoint

Incomplete advanced authentication prevents the app from starting. The destination URL and credentials are never printed to the app log.

### `log_level`

Controls Alloy's own logging verbosity, not the logs being shipped.

Allowed values:

```text
debug, info, warn, error
```

Default: `info`.

### `journal_priority_as_level`

Preserves systemd/journald priority as `journal_priority` and maps it to the normalized `level` label.

Default: `true`.

This is useful as a fallback for host/systemd logs that do not include their own severity. Docker/HAOS container logs can be misleading here because stderr is often stamped as `err`, so keep the app-level parsers enabled to override this when a real application severity is present.

Priority synonyms are normalized into `debug`, `info`, `warning`, `error`, or `critical` (`emerg`, `alert`, and `crit` all become `critical`), while the original keyword remains available in `journal_priority`.

Kernel audit records carry no journald priority at all; they are given `level=info` so they do not ship without a level.

### `parse_app_log_level`

Parses embedded lowercase app severities such as:

```text
level=info
level=warn
level:error
level: error
level="error"
error: request failed
warning: token refresh slow
s6-rc: info: service legacy-services: starting
cont-init: info: running /etc/cont-init.d/00-banner.sh
INFO:     Application startup complete
2026-12-18 14:52:12 WARNING:my.logger:slow response
[12:00:01] WARNING: bashio::addon.ingress_port is deprecated
[ERROR] plugin/errors: 2 example. HTTPS: plugin/forward: no next plugin found
21 Dec 10:00:00 - [error] [function:watcher] NoConnectionError
Fatal error while loading config: while parsing a block mapping
```

Besides the `level=` key/value form, six line-start forms are recognized:

- **Bare prefix** — a lowercase severity at the very start of the line followed by `: `, common in Node-based add-ons.
- **s6 prefix** — the same, behind an `s6-*:` program name or one of s6-overlay's legacy stages (`cont-init:`, `cont-finish:`, `services-up:`, `fix-attrs:`). Every s6-overlay based add-on prints `s6-rc: info: ...` to stderr when it starts and stops, which journald alone labels as errors.
- **Uppercase prefix** — `INFO:`, `WARNING:`, `ERROR:` and so on, optionally after a timestamp or bashio's `[HH:MM:SS]`: the default format of Python's `logging`, of uvicorn and of bashio.
- **Bracketed level** — a whole severity word in square brackets, either case: `[ERROR] ...` as written by CoreDNS (the Supervisor DNS plugin), or Node-RED's `21 Dec 10:00:00 - [error] ...`. Brackets around anything else (`[homeassistant.core]`, `[audit]`) are ignored.
- **Fatal error** — the words `Fatal error` at the very start of the line, as printed by Home Assistant Core's config check (`Fatal error while loading config: ...`) and by PHP. Labelled `critical`.
- **libwebsockets / ttyd** — `[2026/12/24 07:04:43:1234] N: ...`, written on stderr by the web terminal many add-ons embed. The letter is the level: `E` → `error`, `W` → `warning`, `D` → `debug`, and `N`, `I`, `U` → `info`.

All six are anchored to the start of the line, so `the call returned error: foo` does not match, any other leading token blocks it (`nginx: info: ...` does not match), and a delimiter is required after the token so `errors were encountered` and `INFORMATION: ...` do not either.

Logs from the OpenThread Border Router add-on use a single bracketed letter (`[N] MeshForwarder-: ...`). That form is mapped for that container only — `[C]` → `critical`, `[W]` → `warning`, `[N]`/`[I]` → `info`, `[D]` → `debug` — because a one-letter marker is too ambiguous to match anywhere else.

Four sources have no severity token to parse and are handled by the shape of the line instead:

- **SSH add-ons** — sshd writes routine session events (`Accepted publickey for ...`, `Disconnected from user ...`, `Received disconnect from ...`, `Connection closed by <address>`, `Server listening on ...`, `Received signal 15; terminating.`) to stderr. In any container whose name contains `ssh` they are labelled `info`. They are never dropped — they are the login audit trail — and failed or invalid logins keep `error`.
- **Supervisor image builds** — when the Supervisor builds a locally built add-on, the build output arrives from an `app_builder_<slug>` container on stderr. It is labelled `info` unless the line reports an `ERROR`.
- **Puppet add-on** — it relays the console of the browser it drives. In any container whose name contains `puppet`, `CONSOLE ERR ...` and `PAGE ERROR ...` are labelled `error`, and `CONSOLE WAR ...` and `REQUEST-FAILED ...` are labelled `warning`.
- **MCP server add-ons** — servers built on FastMCP print a boxed start banner on stderr. In any container whose name contains `mcp`, a line drawn as a box row (it starts and ends with a box edge such as `│`) is labelled `info`. A Rich traceback is drawn in the same kind of box, so its boxed rows are `info` too; the `ERROR` line that announces it keeps its level.

Default: `true`.

When matched, this overrides the journald fallback `level`. This fixes add-ons such as CrowdSec where routine LAPI logs contain `level=info` but are written on a stream journald labels as error — and the reverse case, where an add-on's `error:`/`warn:` lines go to stdout and would otherwise be labelled `info`.

Lines with no severity token at all — bare prose, stack-trace continuations, object dumps — still fall back to `journal_priority_as_level`. For an add-on that prints such continuations without timestamps, `join_indented_lines_containers` folds them into the record they belong to.

Values are normalized as follows: `trace`/`debug` → `debug`, `notice` → `info`, `warn`/`warning` → `warning`, and `fatal`/`panic`/`critical` → `critical`.

### `parse_ha_log_level`

Parses the leading severity of Python-style log records — a timestamp (or `[bracket]` prefix) followed by an uppercase level:

```text
2026-12-18 10:00:00.000 INFO (MainThread) [homeassistant.core] Starting
DEBUG, INFO, NOTICE, WARNING, WARN, ERROR, CRITICAL, FATAL
```

Default: `false`.

When enabled, it sets:

- `ha_level` to the original level, for example `INFO`
- `level` to normalized lowercase severity, for example `info`

This makes the application's own severity override Docker/journald stream priority.

Since 1.6.0 this applies to **every** journal record, not only Home Assistant Core and Supervisor: ESPHome, Music Assistant, Matter Server and any other add-on using this format are covered without listing them. (The option keeps its historical name.)

The parser only accepts a severity in the leading timestamp-and-level portion of a record. Severity words appearing later in the message do not change the label. ANSI color codes around the timestamp and severity are tolerated, and `WARN` is recognized and normalized to `warning`. Matter Server's `NOTICE` and `FATAL` become `info` and `critical`.

Note that the `journal_priority` label always preserves the raw journald priority keyword, so HA/Supervisor records written to stderr keep `journal_priority=error` even after this parser corrects `level`. Alert on `level`, not `journal_priority`.

### `parse_python_log_containers`

Optional container-name regex fragment naming additional containers whose multi-line records (tracebacks) `multiline_python_logs` should re-join:

```yaml
parse_python_log_containers: "app_5c53de3b_esphome|app_d5369777_music_assistant"
```

Only list containers that log *every* record with a leading timestamp, as HA Core does — the joiner treats any line without one as a continuation of the previous record. Only letters, digits, and basic regex characters are accepted.

It is not limited to Python: Z-Wave JS (`app_core_zwave_js`) starts every record with a timestamp and prints object dumps as indented continuation lines, so listing it joins each dump into one record.

Since 1.6.0 this option no longer affects severity parsing: `parse_ha_log_level` covers all containers on its own. It only widens multiline joining.

Container names: Supervisor renamed add-on containers from `addon_<slug>` to `app_<slug>`. Either prefix in this option matches both, so a value written before the rename keeps working. Find the current names in your log backend's `container_name` label.

### `strip_ansi_colors`

Removes ANSI terminal color escape sequences (for example `\x1b[32m`) from log messages before shipping.

Default: `true`.

HA Core, Supervisor, and many add-ons colorize their output; the raw escape codes pollute full-text search and rendering in the log backend. Disable only if you want byte-identical original messages.

Blank lines are always dropped, and that check runs after this strip, so a line consisting only of color codes is dropped too.

### `multiline_python_logs`

Re-joins multi-line Python log records (tracebacks) into a single record before shipping.

Default: `true`.

Journald stores one entry per stderr line, so a Python traceback from HA Core otherwise arrives as dozens of separate fragment records. A new record starts at the leading timestamp that every real log line carries; continuation lines are appended to the previous record, with a 1-second flush timeout and a 256-line cap.

The last line of a burst is held for that second in case a continuation follows. A line still held when the add-on stops or restarts is lost, which is why the timeout is short (it was 3 seconds before 1.7.2).

Applies to `homeassistant` and `hassio_supervisor`, plus any containers named in `parse_python_log_containers`. It works independently of `parse_ha_log_level`.

### `join_indented_lines_containers`

Optional container-name regex fragment naming containers whose indented lines should be joined to the record above them:

```yaml
join_indented_lines_containers: "app_020296af_onstar2mqtt.*"
```

Default: unset (no container is affected).

`multiline_python_logs` needs every record to start with a timestamp. Many Node.js add-ons print none: an error is a head line, then an indented stack trace, then an indented object dump closed by `}` — and each of those lines arrives as its own `error` record. For the containers listed here, a new record starts at any line that does not begin with whitespace or a closing bracket (`}`, `]`, `)`); everything else is appended to the previous record, with the same 1-second flush timeout and a 1024-line cap (object dumps run long).

List only containers whose output really has that shape: an add-on that indents unrelated lines would have them glued to whatever came before. Container-name rules are the same as for `parse_python_log_containers` (`addon_` and `app_` are interchangeable; only letters, digits, and basic regex characters are accepted).

### `drop_message_regex`

Optional [RE2](https://github.com/google/re2/wiki/Syntax) regular expression. Journal messages matching it are dropped before shipping — they never reach the log backend.

Default: unset (nothing is dropped).

Use this to silence high-volume noise at the source, for example bluetoothd BLE discovery spam and kernel audit records:

```yaml
drop_message_regex: "Unable to (create object for found device|register device interface for) |proctitle=2F63726F"
```

The regex is matched against the message after ANSI stripping and before multiline joining and level parsing. A partial match anywhere in the message drops the record; anchor with `^`/`$` for whole-line matching. Combine multiple patterns with `|`. Dropped records are gone permanently — prefer patterns tight enough that they cannot match anything you might later need.

### `journal_max_age`

Controls how far Alloy looks back in the journal when it has no saved position. Use a **positive** Alloy duration such as `7h` or `24h` — zero or negative values are rejected at startup, because `max_age` also caps how old a saved position may be before it is discarded (with `0h` every restart would replay the entire journal retention as duplicates).

Default: `7h`.

The journal position survives restarts, rebuilds, and updates (it is stored in the add-on's persistent `/data`). Uninstalling and reinstalling the add-on wipes `/data`, so the next start re-ships the last `journal_max_age` of journal entries, which appear as duplicate records in the destination.

### `additional_config`

Optional raw Alloy config appended to the generated config. This can define independent additional components but cannot modify the generated journal and write components. A syntax error here prevents Alloy from starting.

The complete generated configuration is validated before the Alloy service starts.

## Level precedence

When all normalization toggles are enabled, the effective `level` label is determined in this order:

1. Generic embedded app severity from `parse_app_log_level`.
2. Leading Python-style severity from `parse_ha_log_level`.
3. Journald priority fallback from `journal_priority_as_level`.

This keeps useful severity labels for host logs while preventing add-ons from being falsely labeled as errors just because they wrote to stderr.

## What gets shipped

All systemd journal entries from HAOS, including:

- Home Assistant Core logs
- Add-on/app container logs
- Supervisor logs
- Host system logs such as kernel and network services

Labels applied when available:

```text
unit, hostname, syslog_identifier, transport, container_name, journal_priority, level, ha_level
```

## Ingress UI

The Grafana Alloy pipeline inspector is fully integrated into Home Assistant. Simply click on the add-on in your sidebar or click **Open Web UI** to view component health, the pipeline DAG, and live-stream logs.

The UI is reachable only through Home Assistant Ingress, which authenticates the user; connections from anywhere else, including other add-on containers, are refused.

## License

MIT
