# Multi-platform base image (amd64 + arm64); replaces the deprecated build.yaml
ARG BUILD_FROM=ghcr.io/home-assistant/base-debian:bookworm

FROM alpine:3.23 AS alloy-downloader

ARG TARGETARCH
ARG BUILD_ARCH
ARG ALLOY_VERSION=1.22.1
ARG ALLOY_SHA256_AMD64=e4217fa90d5030aa2a1d4ea2b4300b0a4b54f9a11f5e81f2c83e6f1c80376e57
ARG ALLOY_SHA256_ARM64=9a04e335264053da88349aa0329b0717a6b3e8f52118b417359e6830ef8c5528

SHELL ["/bin/ash", "-eo", "pipefail", "-c"]

RUN apk add --no-cache ca-certificates curl unzip

RUN set -eux; \
    target_arch="${TARGETARCH:-${BUILD_ARCH:-}}"; \
    case "${target_arch}" in \
        amd64) alloy_arch="linux-amd64"; alloy_sha256="${ALLOY_SHA256_AMD64}" ;; \
        arm64|aarch64) alloy_arch="linux-arm64"; alloy_sha256="${ALLOY_SHA256_ARM64}" ;; \
        *) echo "Unsupported target architecture: ${target_arch}" >&2; exit 1 ;; \
    esac; \
    archive="alloy-${alloy_arch}.zip"; \
    curl -fsSL "https://github.com/grafana/alloy/releases/download/v${ALLOY_VERSION}/${archive}" -o "/tmp/${archive}"; \
    printf '%s  %s\n' "${alloy_sha256}" "/tmp/${archive}" | sha256sum -c -; \
    unzip "/tmp/${archive}" -d /tmp/alloy; \
    mkdir -p /out; \
    mv "/tmp/alloy/alloy-${alloy_arch}" /out/alloy; \
    chmod 0755 /out/alloy

FROM ${BUILD_FROM}

ARG BUILD_VERSION=dev

RUN if command -v apk > /dev/null 2>&1; then \
      apk add --no-cache ca-certificates jq curl nginx; \
    else \
      apt-get update \
      && apt-get install -y --no-install-recommends ca-certificates jq curl nginx \
      && rm -rf /var/lib/apt/lists/*; \
    fi

COPY --from=alloy-downloader /out/alloy /usr/bin/alloy
COPY rootfs /

# Pre-create directories (rootfs is read-only at runtime in HA Supervisor)
# and ensure scripts are executable
RUN mkdir -p /etc/alloy /data/alloy \
 && chmod 0755 \
      /etc/s6-overlay/s6-rc.d/init-alloy/run \
      /etc/s6-overlay/s6-rc.d/alloy/run \
      /etc/s6-overlay/s6-rc.d/nginx/run \
      /etc/s6-overlay/s6-rc.d/nginx/finish \
      /usr/local/bin/render-alloy-config

# Probe Alloy directly on its loopback listener, NOT the ingress port: nginx
# on 12345 rewrites every path under the UI prefix, where Alloy's single-page
# UI answers 200 with index.html for anything — so a probe through it reports
# healthy no matter what state Alloy is in.
# Exec form: no shell in between. -o discards the body; curl -f already exits
# non-zero on an HTTP error, which Docker treats as unhealthy.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD ["curl", "-fsS", "-o", "/dev/null", "http://127.0.0.1:12346/-/ready"]

LABEL \
    io.hass.type="app" \
    io.hass.name="Grafana Alloy" \
    io.hass.description="Ship HAOS logs to Loki via Grafana Alloy" \
    io.hass.version="${BUILD_VERSION}" \
    org.opencontainers.image.title="Home Assistant App: Grafana Alloy" \
    org.opencontainers.image.description="Ship Home Assistant OS logs to Loki via Grafana Alloy" \
    org.opencontainers.image.source="https://github.com/jsmith432/ha-addon-alloy" \
    org.opencontainers.image.licenses="MIT" \
    org.opencontainers.image.version="${BUILD_VERSION}"
