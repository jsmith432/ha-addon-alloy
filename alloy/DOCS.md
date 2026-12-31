# Grafana Alloy for Home Assistant

Ship Home Assistant OS logs to a remote [Loki](https://grafana.com/oss/loki/) compatible endpoint using [Grafana Alloy](https://grafana.com/docs/alloy/latest/). VictoriaLogs is supported through its Loki ingestion endpoint.

This add-on replaces the deprecated Promtail add-on, which is incompatible with modern HAOS versions (11+) due to systemd 252+ compact journal format changes.

## What it collects

The add-on reads the HAOS systemd journal through the Supervisor `journald: true` permission. On HAOS, that journal includes:

- Home Assistant Core logs
- Supervisor logs
- Add-on/app container logs
- Host OS/service logs

## Configuration

### Required

#### `loki_url`

The full Loki-compatible push endpoint.

Examples:

```yaml
loki_url: "http://192.168.1.45:3100/loki/api/v1/push"
loki_url: "http://192.168.1.45:9428/insert/loki/api/v1/push" # VictoriaLogs
```

Notes:

- Leading/trailing whitespace is trimmed before Alloy starts.
- Authentication is disabled by default for local-LAN endpoints.
- If this URL is wrong or unreachable, Alloy can start but log delivery will fail.

### Advanced authentication

Set `advanced_auth: true` only when the Loki-compatible endpoint requires authentication. URL-only, unauthenticated operation remains the default.

#### Basic authentication

```yaml
loki_url: "https://logs.example.net/loki/api/v1/push"
advanced_auth: true
auth_type: basic
auth_username: "123456"
auth_password: "secret"
```

#### Bearer authentication

```yaml
loki_url: "https://gateway.example.net/loki/api/v1/push"
advanced_auth: true
auth_type: bearer
bearer_token: "secret-token"
```

Basic and bearer authentication are mutually exclusive. When advanced authentication is enabled, the selected mode's required fields must be present or the app will stop with a configuration error.

Optional advanced endpoint fields:

- `tenant_id`: Loki tenant identifier (`X-Scope-OrgID`)
- `tls_ca_pem`: PEM-encoded CA certificate for a private HTTPS endpoint

Credential fields are masked in the Home Assistant configuration UI. The app never writes the destination URL, password, or token to its log.

### Optional toggles

#### `log_level`

Controls Alloy's own log verbosity, not the verbosity of logs being shipped.

Default:

```yaml
log_level: info
```

Allowed values:

```yaml
debug | info | warn | error
```

Use `debug` only while troubleshooting Alloy itself; it can be noisy.

#### `journal_priority_as_level`

Preserves systemd/journald priority in `journal_priority` and maps it into the normalized `level` label.

Default:

```yaml
journal_priority_as_level: true
```

Why this exists:

- Many host/systemd journal entries do not contain an application-level severity in the message body.
- Journald priority is often the best available severity for host services.
- Keeping this enabled preserves useful queries such as `level="error"` for logs with no embedded severity.
- Priority synonyms are normalized into `debug`, `info`, `warning`, `error`, or `critical` (`emerg`, `alert`, and `crit` become `critical`); the original keyword remains in `journal_priority`.
- Kernel audit records carry no journald priority at all; they are given `level="info"` so they do not ship without a level.

Caveat:

- Docker/HAOS container logs can inherit priority from the output stream: stdout often maps to `info`, stderr often maps to `err`.
- Some add-ons write normal informational output to stderr, so journald priority alone can mislabel routine logs as `level="error"`.

Recommended setting:

- Keep enabled when `parse_app_log_level` and `parse_ha_log_level` are also enabled.
- Application-level parsers override this fallback when they recognize a real app severity.
- Disable only if you want no journald fallback `level` label at all.

#### `parse_app_log_level`

Parses embedded lowercase application severities from generic app logs and writes them to the normalized `level` label.

Default:

```yaml
parse_app_log_level: true
```

Recognized examples:

```text
level=info
level=warn
level:error
level: error
level="error"
level=fatal
error: something failed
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

- **Bare prefix** — a lowercase severity at the very start of the line,
  followed by `: `. Many Node-based add-ons log this way.
- **s6 prefix** — the same, behind an `s6-*:` program name or one of
  s6-overlay's legacy stages (`cont-init:`, `cont-finish:`, `services-up:`,
  `fix-attrs:`). Every s6-overlay based add-on prints `s6-rc: info: ...` lines
  to stderr when it starts and stops; without this they are all labelled
  `error`.
- **Uppercase prefix** — `DEBUG:`, `INFO:`, `NOTICE:`, `WARNING:`, `ERROR:`,
  `CRITICAL:`, optionally after a timestamp or bashio's `[HH:MM:SS]`. This is
  the default format of Python's `logging` module, of uvicorn and of bashio.
- **Bracketed level** — a whole severity word in square brackets, in either
  case: `[ERROR] ...` as written by CoreDNS (the Supervisor DNS plugin), or
  Node-RED's `21 Dec 10:00:00 - [error] ...`.
- **Fatal error** — the words `Fatal error` at the very start of the line, as
  printed by Home Assistant Core's config check
  (`Fatal error while loading config: ...`) and by PHP. Labelled `critical`.
- **libwebsockets / ttyd** — `[2026/12/24 07:04:43:1234] N: ...`, written on
  stderr by the web terminal many add-ons embed. The letter is the level: `E`
  is `error`, `W` is `warning`, `D` is `debug`, and `N`, `I` and `U` are
  `info`.

All six are anchored to the start of the line, so they do not fire on prose
that merely contains a severity word:

```text
the call returned error: foo     -> no match (not at line start)
nginx: info: worker started      -> no match (only an s6-overlay name may precede the severity)
[homeassistant.core] started     -> no match (the brackets must hold a severity word)
errors were encountered          -> no match (needs a delimiter after the token)
INFORMATION: see below           -> no match (the colon must follow the level directly)
```

OpenThread Border Router is a special case. Its lines carry a single bracketed
letter — `[N] MeshForwarder-: ...` — which is too ambiguous to match in
general, so it is mapped for that add-on's container only:

| Marker | `level` |
|--------|---------|
| `[C]` | `critical` |
| `[W]` | `warning` |
| `[N]`, `[I]` | `info` |
| `[D]` | `debug` |

Four sources have no severity token to parse and are recognized by the shape
of the line instead:

- **SSH add-ons.** sshd writes routine session events to stderr, so each
  login and logout used to ship as `error`. In any container whose name
  contains `ssh`, these lines are labelled `info`:

  ```text
  Accepted publickey for root from 192.0.2.10 port 59528 ssh2: ...
  Disconnected from user root 192.0.2.10 port 59528
  Received disconnect from 192.0.2.10 port 39532:11: disconnected by user
  Connection closed by 192.0.2.10 port 40000
  Server listening on 0.0.0.0 port 22.
  Received signal 15; terminating.
  ```

  They are relabelled, never dropped: `Accepted ...` is the login audit
  trail. `Failed password ...`, `Invalid user ...` and
  `Connection closed by authenticating user ...` are left alone and keep
  `error`.
- **Supervisor image builds.** When the Supervisor builds a locally built
  add-on, the build output arrives from an `app_builder_<slug>` container on
  stderr. It is labelled `info` unless the line reports an `ERROR`.
- **Puppet add-on.** It relays the console of the browser it drives, with no
  severity token. In any container whose name contains `puppet`:

  | Line starts with | `level` |
  |------------------|---------|
  | `CONSOLE ERR`, `PAGE ERROR` | `error` |
  | `CONSOLE WAR`, `REQUEST-FAILED` | `warning` |
- **MCP server add-ons.** Servers built on FastMCP print a boxed start banner
  on stderr. In any container whose name contains `mcp`, a line drawn as a box
  row (it starts and ends with a box edge such as `│`) is labelled `info`. A
  Rich traceback is drawn in the same kind of box, so its boxed rows are
  `info` too; the `ERROR` line that announces it keeps its level.

Lines carrying no severity token at all — bare prose, stack-trace
continuations, object dumps — still fall back to `journal_priority_as_level`,
which labels anything written to stderr as `error` regardless of content. For
an add-on that prints such continuations without timestamps,
`join_indented_lines_containers` folds them into the record they belong to.

Recognized values:

```text
trace, debug, info, notice, warn, warning, error, fatal, critical, panic
```

Normalized values:

- `trace`, `debug` → `debug`
- `info`, `notice` → `info`
- `warn`, `warning` → `warning`
- `error` → `error`
- `fatal`, `critical`, `panic` → `critical`

Why this exists:

- Some add-ons, such as CrowdSec, include the true app severity in the log line (`level=info`) while Docker/journald marks the stream as `err`.
- This parser makes the embedded application severity authoritative.

Precedence:

- If a line contains a recognized `level=...` or `level:...`, or starts with one of the prefix forms above, that value becomes `level`.
- If no embedded app level exists, the existing `level` label is left alone, usually from `journal_priority_as_level`.

Recommended setting:

- Keep enabled for most installations.
- Disable only if an application uses `level=` for something that is not severity.

#### `parse_ha_log_level`

Parses the leading severity of Python-style log records — a timestamp (or `[bracket]` prefix) followed by an uppercase level, as written by Home Assistant Core, Supervisor, and most Python-based add-ons — and writes both labels:

- `ha_level`: original spelling (`DEBUG`, `INFO`, `NOTICE`, `WARNING`, `WARN`, `ERROR`, `CRITICAL`, `FATAL`)
- `level`: normalized lowercase severity (`debug`, `info`, `warning`, `error`, `critical`)

Default:

```yaml
parse_ha_log_level: false
```

Recognized shape:

```text
2026-12-18 10:00:00.000 INFO (MainThread) [homeassistant.core] Starting
2026-12-18 01:58:40.219 WARN   Controller Node availability changed
```

Scope:

- Applies to every journal record. Since 1.6.0 there is no container list for severity parsing: ESPHome, Music Assistant, Matter Server and any other add-on logging in this shape are covered automatically, and the `ha_level` label appears on their records too. The option name is historical.
- Records without a leading timestamp-and-level are left untouched.

Why this exists:

- HA Core/Supervisor messages can be written through a stream that journald marks as error even when the message is `INFO`.
- This parser makes HA's own application-level severity authoritative while retaining `ha_level` for HA-specific dashboarding.
- The severity must appear in the leading timestamp-and-level portion of the record, so severity words in the message body cannot overwrite the real level.
- Leading ANSI color codes are tolerated: HA Core and Supervisor colorize their journald output (for example `ESC[32m` before an `INFO` line), and the parser matches through them. `WARN` is also recognized and normalized to `warning`; Matter Server's `NOTICE` and `FATAL` become `info` and `critical`.
- The `journal_priority` label always keeps the raw journald keyword. Records written to stderr keep `journal_priority=error` even after this parser sets `level` correctly, so alerting and filtering should use `level`.

Recommended setting:

- Enable if you query or alert on `level`. Python programs log to stderr, so without it nearly all of their routine `INFO` records are labelled `error`.
- Leave disabled only if you want journald stream priority to remain the `level` source for these records.

#### `parse_python_log_containers`

Optional container-name regex fragment naming additional containers whose multi-line records `multiline_python_logs` should re-join.

Example:

```yaml
parse_python_log_containers: "app_5c53de3b_esphome|app_d5369777_music_assistant"
```

Why this exists:

- Add-ons such as ESPHome and Music Assistant use the same log format as HA Core, so their tracebacks are split into one record per line in exactly the same way.
- Joining cannot be applied to every container: it treats any line without a leading timestamp as a continuation of the previous record, which would glue unrelated lines together for an add-on that mixes formats. List only containers that log *every* record with a leading timestamp.
- It is not limited to Python. Z-Wave JS (`app_core_zwave_js`) starts every record with a timestamp and prints object dumps as indented continuation lines, so listing it joins each dump into one record instead of a dozen fragments.

Notes:

- Since 1.6.0 this option only widens multiline joining. Severity parsing no longer needs it — `parse_ha_log_level` covers all containers. It has no effect when `multiline_python_logs` is disabled.
- Container names changed: Supervisor renamed add-on containers from `addon_<slug>` to `app_<slug>`. Either prefix in this option matches both generations, so a value written before the rename keeps working. To find a container's current name, look at the `container_name` label in your log backend.
- Only letters, digits, and the regex characters `_ . - | * + ? ( ) [ ] { } ^ $` are accepted. Anything else fails validation before Alloy starts.

#### `strip_ansi_colors`

Removes ANSI terminal color escape sequences from log messages before any parsing or shipping.

Default:

```yaml
strip_ansi_colors: true
```

Why this exists:

- HA Core, Supervisor, and many add-ons colorize their output. The raw escape codes (for example `ESC[32m`) pollute full-text search, waste storage, and render as noise in log UIs.

Recommended setting:

- Keep enabled. Disable only if you need byte-identical original messages.

Blank lines are always dropped. That check runs after this strip, so a line consisting only of color codes is dropped as well instead of shipping as an empty record.

#### `multiline_python_logs`

Re-joins multi-line Python log records — most importantly tracebacks — into a single record before shipping.

Default:

```yaml
multiline_python_logs: true
```

Why this exists:

- Docker's journald logging driver stores one journal entry per stderr line, so a Python traceback from HA Core arrives in the log backend as dozens of separate fragment records with no context.
- This stage buffers lines per container stream: a new record starts at the leading timestamp (or bracket prefix) that every real Python-style log line carries; lines without one (traceback frames, continuation lines) are appended to the previous record.

Scope:

- Applies to `homeassistant` and `hassio_supervisor` container logs, plus any containers added via `parse_python_log_containers`. It works independently of `parse_ha_log_level`.

Behavior details:

- A partial record is flushed after 1 second of no continuation, and records are capped at 256 lines.
- The joined record carries the timestamp and (with `parse_ha_log_level`) the severity of its first line, so a whole traceback ships as one `level=error` record.
- Buffering adds about 1 second of delivery latency to the last record in a burst from these containers.
- A line still held in that buffer when the add-on stops or restarts is lost. The hold time was 3 seconds before 1.7.2; it is kept short to narrow that window.

Recommended setting:

- Keep enabled. Disable only if you need strict one-journal-entry-per-record shipping.

#### `join_indented_lines_containers`

Optional container-name regex fragment naming containers whose indented lines should be joined to the record above them.

Default: unset (no container is affected).

Example:

```yaml
join_indented_lines_containers: "app_020296af_onstar2mqtt.*"
```

Why this exists:

- `multiline_python_logs` needs every record to start with a timestamp. Many Node.js add-ons print none. An error is a head line, then an indented stack trace, then an indented object dump closed by `}`:

  ```text
  Authentication failed: OPError: expected 200 OK, got: 404 Not Found
      at processResponse (/app/node_modules/openid-client/lib/helpers/process_response.js:41:11)
      at Client.grant (/app/node_modules/openid-client/lib/client.js:1381:22)
    error: 'expected 200 OK, got: 404 Not Found'
  }
  ```

  Journald stores each of those lines separately, so one failure can arrive as dozens of `error` records.

Behavior details:

- For the listed containers, a new record starts at any line that does not begin with whitespace or a closing bracket (`}`, `]`, `)`). Everything else is appended to the previous record.
- A partial record is flushed after 1 second, as in the Python joiner. Records are capped at 1024 lines, because a Node.js object dump of a failed HTTP request runs to several hundred.
- The joined record keeps the timestamp and `level` of its first line.

Notes:

- List only containers whose output really has that shape. An add-on that indents unrelated lines would have them glued to whatever came before.
- Container names follow the same rules as `parse_python_log_containers`: `addon_` and `app_` are interchangeable, and only letters, digits, and the regex characters `_ . - | * + ? ( ) [ ] { } ^ $` are accepted.

#### `drop_message_regex`

Optional [RE2](https://github.com/google/re2/wiki/Syntax) regular expression. Journal messages matching it are dropped before shipping.

Default: unset (nothing is dropped).

Example — silence bluetoothd BLE discovery spam and kernel audit records:

```yaml
drop_message_regex: "Unable to (create object for found device|register device interface for) |proctitle=2F63726F"
```

Behavior details:

- Matched against the message after ANSI stripping (when enabled) and before multiline joining and level parsing.
- A partial match anywhere in the message drops the record; anchor with `^`/`$` for whole-line matching.
- Combine multiple patterns with `|`.
- Dropped records never reach the log backend — prefer tight patterns over broad ones, since there is no way to recover a dropped record later.
- An invalid regex prevents Alloy from starting: Alloy exits with a `regex compilation error` naming the pattern, and the app restarts in a loop until the option is corrected. Check the app log if no logs arrive after changing this option.

#### `journal_max_age`

Controls the oldest journal entries Alloy reads when it has no saved position.

Default:

```yaml
journal_max_age: 7h
```

Use a **positive** Alloy duration such as `7h` or `24h`. A larger value can replay more historical records on first start and may cause the remote Loki endpoint to reject entries that are older than its ingestion window.

Warning — this value also limits how old a saved journal position may be:

- Alloy discards the saved position when the entry it points at is older than `journal_max_age`, and falls back to time-based seeking. Do not set it shorter than the longest add-on downtime you expect, or a long outage will replay `journal_max_age` of history instead of resuming precisely.
- Zero or negative values are rejected at startup. With `0h`, every saved position would be "too old", and the zero fallback reads the journal **from the beginning** — every restart would re-ship the entire journal retention as duplicates.

The journal position is stored in the add-on's persistent `/data` and survives restarts, rebuilds, and updates. Uninstalling and reinstalling the add-on wipes `/data`, so the next start re-ships the last `journal_max_age` of entries — these arrive as duplicate records in the destination.

#### `additional_config`

Raw Alloy config appended verbatim to the generated config.

Default: unset.

Warning:

- This is an escape hatch for advanced users.
- It can define independent additional components but cannot modify the generated journal and write components.
- Syntax errors here will prevent Alloy from starting.
- The complete generated configuration is validated before the Alloy service starts.
- Prefer built-in options when possible.

## Level precedence

When all normalization toggles are enabled, `level` is resolved in this order:

1. `parse_app_log_level` — generic embedded app severity such as `level=info`.
2. `parse_ha_log_level` — leading Python-style `DEBUG`/`INFO`/`WARNING`/`ERROR`/`CRITICAL`.
3. `journal_priority_as_level` — journald priority fallback for messages without embedded severity.

This keeps useful journald severity for host logs while preventing app logs from being mislabeled because they were written to stderr.

## Labels

All journal entries are shipped with these labels when available:

| Label | Source |
|-------|--------|
| `job` | Static value: `systemd-journal` |
| `unit` | systemd unit name |
| `hostname` | journal hostname |
| `syslog_identifier` | process/add-on identifier |
| `transport` | journal transport type |
| `container_name` | Docker container name for add-ons |
| `journal_priority` | original systemd journal priority keyword when priority parsing is enabled |
| `level` | normalized severity from app parser, HA parser, or journald fallback |
| `ha_level` | original leading Python-style level (any container) when `parse_ha_log_level` is enabled |

## Grafana Alloy UI

The Alloy diagnostic UI is fully integrated into Home Assistant via Ingress. Once the add-on is started, a new **Grafana Alloy** link will appear in your Home Assistant sidebar.

Clicking this link will securely open the Alloy UI directly within Home Assistant, requiring no additional network port configurations or separate authentication.

The UI accepts connections only from the Home Assistant Ingress gateway. It cannot be reached directly from the network or from other add-ons.

Use it to inspect component health, view the pipeline DAG, live-stream component logs, and troubleshoot issues.

## Troubleshooting

- **No logs in Loki/VictoriaLogs**: verify `loki_url` is reachable from HAOS and check Alloy logs for write errors.
- **App stops before Alloy starts**: check for a missing URL, incomplete advanced authentication, an unavailable journal mount, or an Alloy validation error.
- **Authentication rejected**: confirm `advanced_auth`, `auth_type`, and the selected mode's credential fields. Do not place credentials directly in `loki_url`.
- **App crashes on start**: check the app log for Alloy config errors. Set `log_level: debug` only if needed.
- **`level="error"` on routine add-on logs**: keep `journal_priority_as_level: true`, but enable `parse_app_log_level` and `parse_ha_log_level` so app severity overrides stream priority. Lines that carry no severity at all (plain prose written to stderr) cannot be corrected and keep the stream's level.
- **Tracebacks from an add-on arrive one line per record**: add its container to `parse_python_log_containers` if it starts every record with a timestamp, or to `join_indented_lines_containers` if it prints none.
- **The last line before an add-on restart is missing**: a line read in the final second or so before this add-on stops can be lost, mostly from containers whose records are joined. Updating or restarting the add-on at a quiet moment avoids it.
- **"timestamp too old" in Loki**: normal on first start if Alloy reads older journal entries; usually resolves once it catches up.

## Support

Report issues at: https://github.com/jsmith432/ha-addon-alloy/issues
