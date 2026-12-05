# build.sh selects the current supported LTS; direct builds follow Ubuntu's default tag.
ARG UBUNTU_IMAGE=ubuntu:latest
FROM ${UBUNTU_IMAGE}

ARG TS_VERSION=latest
ARG TS_SHA256
ARG TARGETARCH=amd64

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=America/Toronto \
    TS_DEBUG_FIREWALL_MODE=nftables

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl jq iproute2 iputils-ping nftables tzdata \
    && if [ "$TS_VERSION" = latest ]; then TS_VERSION=$(curl -fsSL 'https://pkgs.tailscale.com/stable/?mode=json' | jq -er '.TarballsVersion'); fi \
    && if [ -z "$TS_SHA256" ]; then TS_SHA256=$(curl -fsSL "https://pkgs.tailscale.com/stable/tailscale_${TS_VERSION}_${TARGETARCH}.tgz.sha256" | awk '{print $1}'); fi \
    && curl -fsSLo /tmp/ts.tgz "https://pkgs.tailscale.com/stable/tailscale_${TS_VERSION}_${TARGETARCH}.tgz" \
    && echo "${TS_SHA256}  /tmp/ts.tgz" | sha256sum -c - \
    && tar xzf /tmp/ts.tgz -C /tmp \
    && install -m 755 "/tmp/tailscale_${TS_VERSION}_${TARGETARCH}/tailscale" "/tmp/tailscale_${TS_VERSION}_${TARGETARCH}/tailscaled" /usr/local/bin/ \
    && ln -sf "/usr/share/zoneinfo/${TZ}" /etc/localtime && echo "${TZ}" > /etc/timezone \
    && apt-get purge -y curl jq && apt-get autoremove -y \
    && rm -rf /tmp/ts.tgz /tmp/tailscale_* /var/lib/apt/lists/*

COPY killswitch.nft /etc/killswitch.nft
COPY entrypoint.sh ts-up.sh healthcheck.sh /usr/local/bin/

# Instance settings from hosts/<code>.env (via compose build args), read by ts-up.sh and
# entrypoint.sh. Required: an image without them must not build.
ARG CW_NODE_NAME
ARG CW_EXIT_NODE
ARG CW_LAN_CIDRS=
RUN test -n "$CW_NODE_NAME" && test -n "$CW_EXIT_NODE"
ENV CW_NODE_NAME=${CW_NODE_NAME} \
    CW_EXIT_NODE=${CW_EXIT_NODE} \
    CW_LAN_CIDRS=${CW_LAN_CIDRS}

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
