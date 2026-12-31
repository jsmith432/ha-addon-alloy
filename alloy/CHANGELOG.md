# Changelog

## 1.7.2 - 2026-12-31

From a review of a week of stored records after 1.7.1.

### Fixed
- **A line logged just before the add-on stopped could be lost.** The multi-line joiners held the last line of a burst for 3 seconds in case a continuation followed. If the add-on stopped or restarted in that time, Alloy released the line into a writer that had already shut down. The hold time is now 1 second, which narrows the window; it cannot be closed completely.
- **A long object dump was still cut in two.** `join_indented_lines_containers` capped a record at 256 lines, and the dump of a failed HTTP request from a Node.js add-on runs to about 300. The cap for that joiner is now 1024.
- **Messages from the SSH add-on ended in a carriage return.** sshd ends its lines with CR LF and journald keeps the CR. A trailing carriage return is now removed from every message.
- Lines from ttyd, the web terminal many add-ons embed (`[2026/12/24 07:04:43:1234] N: ...`), are written on stderr and were stored as `error`. `parse_app_log_level` now reads the libwebsockets level letter.
- The boxed start banner of FastMCP-based MCP server add-ons, also on stderr, was stored as `error` on every start. In containers whose name contains `mcp`, box rows are now `info`.

### Changed
- Grafana Alloy 1.22.1 → 1.23.0. None of its breaking changes touch the components this add-on uses.

## 1.7.1 - 2026-12-23

Found by comparing the Home Assistant journal line by line with what the log backend stored. Nothing was lost or duplicated; these are the mislabels and oddities that comparison turned up.

### Fixed
- **A line containing only color codes was shipped as an empty record.** The blank-line filter ran before the ANSI strip, so a bare color reset passed the filter and was then stripped to nothing. VictoriaLogs stores such a record as `missing _msg field`. The filter now runs after the strip.
- `Fatal error while loading config: ...`, printed on stdout by Home Assistant Core's config check, was stored as `info`. `parse_app_log_level` now reads `Fatal error` at the start of a line as `critical`.
- The Puppet add-on relays its browser's console with no level token, so page errors were stored as `info`. `CONSOLE ERR` and `PAGE ERROR` are now `error`; `CONSOLE WAR` and `REQUEST-FAILED` are `warning`.
- Every start logged three AppArmor denials in the host audit log: Alloy reading the DMI product UUID and creating `/root/.cache/`, and nginx asking for the `dac_override` capability. None is needed, so the profile now refuses them without logging.

### Added
- **`join_indented_lines_containers`** — opt-in joining for add-ons that print no timestamp, where `multiline_python_logs` cannot work. Node.js prints an error as a head line followed by an indented stack trace and object dump; each line arrived as its own `error` record (about 90 per failure for one add-on). For the containers you list, indented lines and closing brackets are appended to the previous record. Off by default.

## 1.7.0 - 2026-12-21

A release about severity labels: several kinds of line were still stored with the wrong `level`, in both directions.

### Fixed
- **Real errors were stored as `info`.** CoreDNS (the Supervisor DNS plugin) writes `[ERROR] plugin/errors: ...` and Node-RED writes `21 Dec 10:00:00 - [error] ...`; neither shape was parsed, so the level came from the output stream. `parse_app_log_level` now recognizes a whole severity word in square brackets at the start of a line, in either case.
- s6-overlay's legacy stages (`cont-init: info:`, `cont-finish:`, `services-up: info:`, `fix-attrs:`) were still labelled `error`; 1.6.0 only covered program names containing `s6`.
- bashio's `[12:00:01] WARNING: ...` and `[12:00:02] INFO: ...` were not parsed, because of the bracketed time in front of the level.
- Kernel audit records shipped with no `level` label at all, since they carry no journald priority. They now default to `info`.
- Matter Server's `NOTICE` records were only `info` by accident of the stream they were written to, and `FATAL` was not recognized. `parse_ha_log_level` now maps them to `info` and `critical`.

### Added
- **SSH session events are labelled `info`.** sshd writes `Accepted publickey for ...`, `Disconnected from user ...` and similar routine lines to stderr, so every login to an SSH add-on shipped as two or three `error` records. They are relabelled, not dropped — they are the login audit trail — and failed or invalid logins keep `error`.
- **Supervisor image-build output is labelled `info`.** Updating a locally built add-on streams the whole build log from an `app_builder_<slug>` container on stderr, which arrived as a burst of `error` records. A line that reports an `ERROR` keeps `error`.
- Documentation: `parse_python_log_containers` also works for Z-Wave JS (`app_core_zwave_js`), whose object dumps otherwise arrive as one record per indented line.

### Changed
- The container health check is declared in exec form, so it no longer depends on a shell.
- CI lints the Dockerfile with a current hadolint (`hadolint-action` v3.5.0).
- CI references the add-on linter action by its current repository name (`frenck/action-app-linter`).

## 1.6.0 - 2026-12-18

### Fixed
- **Severity parsing silently stopped working for add-ons after the Supervisor container rename.** Supervisor now names add-on containers `app_<slug>` instead of `addon_<slug>`, so an existing `parse_python_log_containers` value such as `addon_5c53de3b_esphome` matched nothing and those add-ons' routine `INFO` records went back to shipping as `level=error`. Either prefix in the option now matches both generations.
- The container health check always reported healthy. It probed `/-/ready` through the ingress proxy, which rewrites every request under the UI path prefix, where Alloy's single-page UI answers `200` for any path. It now probes Alloy's own listener directly.
- The ingress proxy (nginx) is now its own supervised service. It was started as an unsupervised background daemon, so a crash went unnoticed and left the UI dead until the app was restarted. The ingress path lookup also retries instead of giving up on the first slow Supervisor response.
- The app now talks to the Supervisor over its Unix socket when available. Current Supervisor versions deprecate the TCP API for apps, logging a warning and raising a repair issue on every start.
- Alloy no longer logs a spurious `failed to register collector with remote server ... noop client` error on every start (fixed upstream).

### Security
- The ingress proxy now accepts connections only from the Supervisor ingress gateway. Previously any other container on the Home Assistant internal network could read the Alloy UI and its component API — including the generated pipeline configuration — without authentication.

### Changed
- `parse_ha_log_level` now applies to **every** journal record instead of a container list. The leading `<timestamp> LEVEL` shape is specific enough not to need scoping, and a list is exactly what went stale above. ESPHome, Music Assistant, Matter Server and other Python add-ons are covered with no configuration; the `ha_level` label now appears on their records too.
- `parse_python_log_containers` consequently only widens `multiline_python_logs` joining. Existing values keep working. If you set it purely for severity parsing you can remove it.
- `journal_priority_as_level` maps journald `emerg`, `alert`, and `crit` to `level=critical` instead of `error`, matching what `parse_app_log_level` already produces for `fatal`/`panic`. Queries for `level="error"` that should include these need `level=~"error|critical"`.
- Services are registered in `user-bundles.d`, the location current s6-overlay expects; the old one logged a deprecation warning on every start.
- Alloy upgraded 1.17.1 → 1.22.1. No breaking change in 1.18–1.22 affects the components this add-on uses.

### Added
- `parse_app_log_level` recognizes three more line-start forms:
  - `s6-rc: info: ...` — s6-overlay prints these to stderr whenever any add-on starts or stops, so every one of them was labelled `error`.
  - `INFO:`, `WARNING:`, `ERROR:` … directly followed by a colon, optionally after a timestamp — the default format of Python's `logging` and of uvicorn.
  - OpenThread Border Router's bracketed letter (`[N] MeshForwarder-: ...`), mapped for that add-on's container only: `[C]` → `critical`, `[W]` → `warning`, `[N]`/`[I]` → `info`, `[D]` → `debug`. On one installation this was 6,000 false `error` records a week.
- CI now runs the generated pipeline in a real Alloy process, pushes sample log lines through it, and asserts on the resulting labels (`tests/test-pipeline.sh`). Previous tests only compared generated text.
- The release workflow refuses a tag that does not match the add-on version and publishes that version's changelog section as the release notes.

## 1.5.2 - 2026-07-25

### Added
- `parse_app_log_level` now recognizes the bare-prefix form: a severity at the very start of the line followed by `: `, e.g. `error: request failed`. Many Node-based add-ons log this way and previously matched neither parser, so their `level` came entirely from `journal_priority` — i.e. from whether the line went to stdout or stderr rather than from its content. Observed on one add-on: 29.7k such lines per week, of which the `error`/`warn` ones were written to stdout and therefore labelled `info`, making genuine warnings invisible to any severity-based query. The form is anchored to the start of the line, so prose containing a severity word (`the call returned error: foo`) and lines whose leading token is not a severity (`s6-rc: info: service stopping`) are unaffected.

### Fixed
- `parse_app_log_level` now accepts whitespace between the separator and the value, so `level: debug` is recognized. Previously only `level:debug` and `level=debug` matched.

## 1.5.1 - 2026-07-18

### Fixed
- Reject zero or negative `journal_max_age` values at startup with a clear error. `max_age` also acts as the saved-cursor staleness limit in Alloy's journal source: with `0h`, the saved position is discarded as "too old" on every start and the fallback (`Since = 0`) reads the journal from the beginning — so every restart re-shipped the entire journal retention as duplicate records.

## 1.5.0 - 2026-07-18

### Added
- `drop_message_regex` option (optional, default unset): RE2 regex dropping matching journal messages before they are shipped. Runs after ANSI stripping and before multiline joining and level parsing. Useful for high-volume journal noise such as bluetoothd BLE discovery messages or kernel audit records.

## 1.4.1 - 2026-07-14

### Added
- Add-on icon and logo (official Grafana Alloy artwork) shown in the Home Assistant add-on store and info page.

## 1.4.0 - 2026-07-14

### Added
- `multiline_python_logs` option (default `true`): re-joins multi-line Python log records (tracebacks) that journald stores as one entry per line, so they arrive in the log backend as a single record instead of dozens of fragments. Applies to the same containers as `parse_ha_log_level` (`homeassistant`, `hassio_supervisor`, plus any `parse_python_log_containers` extension). A new record starts at the leading timestamp or bracket prefix; continuation lines are appended, with a 3-second flush and a 256-line cap per record.

## 1.3.0 - 2026-07-11

### Added
- `strip_ansi_colors` option (default `true`): removes ANSI terminal color escape sequences from log messages before shipping, improving search and display in the log backend.
- `parse_python_log_containers` option: extends the `parse_ha_log_level` parser to additional containers that log Python-style leading severities (for example ESPHome or Matter Server). Takes a container-name regex fragment such as `addon_5c53de3b_esphome|addon_core_matter_server`.
- The Python-log parser now recognizes `WARN` (normalized to `warning`) and tolerates ANSI color codes between the timestamp and the severity, covering Matter Server's log format.

### Changed
- Replaced the deprecated `build.yaml` with a multi-platform `FROM` default (`ghcr.io/home-assistant/base-debian:bookworm`) directly in the Dockerfile, per the Supervisor BuildKit migration.

### Fixed
- AppArmor profile now grants `setgid`/`setuid` so the nginx ingress proxy no longer logs an `initgroups` error at startup.

## 1.2.5 - 2026-07-11

### Fixed
- `parse_ha_log_level` regex now tolerates the ANSI color codes that HA Core and Supervisor prepend to their journald lines. Since 1.2.3 the anchored regex never matched colored lines, so HA/Supervisor `INFO` records written to stderr fell back to the journald priority and were shipped with `level=error`.

## 1.2.4 - 2026-07-11

### Added
- Added custom, strict AppArmor profile to secure the container execution environment with least-privilege access.
- Enforced Unix `LF` line endings via `.gitattributes` to prevent cross-platform CI linting failures on Windows hosts.

### Changed
- Expanded and updated root README documentation to cover Ingress UI, CI/CD, and AppArmor features.

## 1.2.3 - 2026-07-11

### Added
- Added fully integrated Home Assistant Ingress UI using an internal NGINX reverse proxy. The Alloy web interface can now be accessed securely from the Home Assistant sidebar.
- Added automated CI/CD GitHub Actions workflows (`ci.yaml` and `release.yml`) for robust configuration testing, linting, and semantic releases.

### Changed
- Graduated the add-on stage from `experimental` to `stable`.
- Removed manual host port mapping requirements; `ports` and `webui` configuration are completely superseded by Ingress.
- Replaced outdated Debug UI documentation in `DOCS.md` with Ingress UI instructions.

## 1.2.2 - 2026-07-10

### Fixed
- Removed `pipefail` shell option from the final build stage, as Debian's
  default `/bin/sh` (`dash`) does not support it, which caused the build
  to fail on Home Assistant deployments.

## 1.2.1 - 2026-07-10

### Fixed
- Detect Alpine vs Debian base image at build time so the correct package
  manager (`apk` or `apt-get`) is used. Fixes the `apk: command not found`
  build failure when the Home Assistant Supervisor supplies a Debian base image.
- Remove obsolete `boot` and `watchdog` config keys flagged by the HA add-on
  linter; add a native Docker `HEALTHCHECK` directive instead.
- Set executable permissions on all shell scripts.

## 1.2.0 - 2026-07-10

### Added
- Optional advanced authentication, disabled by default, with mutually exclusive
  Basic and bearer modes.
- Optional Loki tenant ID and custom CA PEM settings for authenticated endpoints.
- Configurable `journal_max_age` with a seven-hour default.
- Home Assistant configuration and network translations.
- Automated render tests, real Alloy configuration validation, shell linting,
  app metadata linting, and amd64/arm64 image builds in CI.

### Changed
- New installations must provide `loki_url`; the unusable container-local
  `localhost` default has been removed. URL-only local-LAN operation remains the
  default and does not require authentication.
- The Alloy diagnostic host port is now disabled by default and must be
  explicitly enabled in Network settings.
- Home Assistant log levels are extracted from the leading timestamp/level
  fields instead of matching severity words anywhere in the message.
- Generic embedded app levels now run after HA parsing, matching the documented
  precedence.
- Journal priority is retained as `journal_priority` and its common synonyms are
  normalized into the `level` label.
- Embedded app severity synonyms such as `warn`, `fatal`, and `panic` are
  normalized to the same stable level vocabulary.
- Migrated to the current multi-platform BuildKit build model and removed the
  obsolete `build.yaml`.

### Security
- Verify downloaded Alloy release archives against pinned publisher SHA-256
  digests before installing them.
- Stop logging the Loki destination URL and render dynamic values as escaped
  Alloy string literals.
- Write generated configuration with mode `0600` and validate it before service
  startup.
- Replace the disabled AppArmor setting with a custom profile and remove the
  unused writable `addon_config` mount.

## 1.1.4 - 2026-07-08

### Changed
- `parse_ha_log_level` now sets both `ha_level` (`DEBUG`, `INFO`, etc.) and the
  normalized lowercase `level` label (`debug`, `info`, etc.) for Home Assistant
  Core and Supervisor logs. This lets HA's application-level severity override
  Docker/journald stream priority, matching the behavior of
  `parse_app_log_level` for `level=...` application logs.

### Documentation
- Expanded README and add-on documentation for every configuration toggle,
  including when to enable/disable each log-level parser and how precedence
  works between journald priority and application-provided severity.

## 1.1.3 - 2026-07-08

### Fixed
- Replace the `parse_app_log_level` guarded `stage.match` selector with a plain
  `stage.regex` using `labels_from_groups = true`. This avoids Alloy selector
  escaping failures while still only overriding `level` when an embedded
  lowercase application severity is present.

## 1.1.2 - 2026-07-08

### Added
- `parse_app_log_level` option (default `true`). Extracts common embedded
  application severities such as `level=info`, `level=warn`, and `level:error`
  into the normalized `level` label.

### Fixed
- Application-provided log levels now override Docker/journald stream priority.
  This prevents add-ons that write normal info output to stderr, such as
  CrowdSec LAPI access logs, from being mislabeled as `level="error"` in
  VictoriaLogs while preserving journald priority as a fallback for messages
  without embedded severity.

## 1.1.1 - 2026-07-07

### Fixed
- Trim leading/trailing whitespace from `loki_url` before rendering the
  config. A pasted leading space previously crash-looped Alloy with
  `first path segment in URL cannot contain colon`.

## 1.1.0 - 2026-07-07

### Added
- `journal_priority_as_level` option (default `true`). Set to `false` to skip
  the journal-priority → `level` label rule — Docker's journald driver assigns
  a fixed priority per stream (stdout=info, stderr=err), so for container logs
  the label reflects the stream, not the real level. (from upstream PR #7)
- `parse_ha_log_level` option (default `false`). Extracts the Python log level
  from Home Assistant Core / Supervisor lines into an `ha_level` label, scoped
  via `stage.match` so other journal streams are unaffected. (from upstream PR #5)

### Changed
- Alloy upgraded 1.13.1 → 1.17.1 (no breaking changes to the components this
  addon uses; breaking changes in 1.14/1.15 are limited to loki.secretfilter
  and otelcol.*).

## 1.0.1 - 2026-07-07

### Changed
- Pass `--disable-reporting` to `alloy run` to disable anonymous usage
  reporting. This also stops the constant "failed to send usage report" log
  spam on networks where stats.grafana.org is unreachable or DNS-blocked.

## 1.0.0 - 2026-02-21

### Added
- Initial release
- Grafana Alloy v1.13.1
- Systemd journal log shipping to Loki
- Journal field relabeling (unit, hostname, syslog_identifier, transport, container_name, level)
- Debug UI on port 12345
- Configurable Loki URL, log level, and additional config
- Watchdog health check via Alloy's `/-/ready` endpoint
- Support for amd64 and aarch64 architectures
