#!/bin/sh
# TailGuard main service script, adapted from upstream
# bin/entrypoint.sh (juhovh/tailguard). Network adjustments (ethtool,
# resolvconf, iptables, ip rules) moved to tailguard-network.service
# and TS_DEST_IP DNAT to tailguard-destip.service (tailguard/default.nix);
# this script only brings WireGuard up and execs containerboot.
# @...@ placeholders are substituted by tailguard/default.nix (replaceVars).
# shellcheck disable=SC3045 # busybox ash supports export -n
set -eu

TG_STATE_DIR="@tgStateDir@"
TG_WG_CONF_DIR="@tgWgConfDir@"
TG_SOCKET="@tgSocketDir@/tailscale.sock"
DELAYED_SCRIPT_PATH="${TG_STATE_DIR}/.delayed-script.sh"
STARTUP_EPOCH_PATH="${TG_STATE_DIR}/.startup-epoch"

log() { printf '%s\n' "$*"; }
# Comma-separated list items, trimmed and non-empty only.
# Prints one item per line.
list_items() {
  printf '%s' "$1" | @coreutils@/bin/tr ',' '\n' |
    @gnused@/bin/sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d'
}
is_ipv4() { @ipcalc@ -s -c -4 "$1" >/dev/null 2>&1; }
is_ipv6() { @ipcalc@ -s -c -6 "$1" >/dev/null 2>&1; }
# Validate comma-separated IPs: at most one per address family.
# $1 = raw value, $2 = variable name shown in error messages.
validate_dest_ips() {
  _seen4="" _seen6=""
  for _ip in $(list_items "$1"); do
    if ! is_ipv4 "$_ip" && ! is_ipv6 "$_ip"; then
      log "Found invalid \$$2 address: $_ip" >&2
      return 1
    elif is_ipv4 "$_ip"; then
      if [ -n "$_seen4" ]; then
        log "Variable \$$2 contains multiple addresses of the same type: $1" >&2
        return 1
      fi
      _seen4="$_ip"
    else
      if [ -n "$_seen6" ]; then
        log "Variable \$$2 contains multiple addresses of the same type: $1" >&2
        return 1
      fi
      _seen6="$_ip"
    fi
  done
}

# Defaults mirror upstream so environment passed by systemd and
# containerboot stay consistent for tgdaemon (which requires them).
if [ "${TG_EXPOSE_HOST:-0}" -eq 1 ]; then
  log "Expose host to Tailscale and WireGuard networks"
else
  export TG_EXPOSE_HOST=0
fi
if [ "${TG_CLIENT_MODE:-0}" -eq 1 ]; then
  log "Using Tailscale client mode, advertisements disabled, exit node allowed"
else
  export TG_CLIENT_MODE=0
fi

PORT_REGEX="^([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])$"
if [ -z "${TG_WEBUI_PORT+set}" ]; then
  log "WebUI not enabled for this instance"
elif printf '%s\n' "${TG_WEBUI_PORT}" | @grep@ -Eq "${PORT_REGEX}"; then
  log "WebUI enabled on port ${TG_WEBUI_PORT}"
  export TG_WEBUI_PORT
else
  log "Invalid \$TG_WEBUI_PORT value: ${TG_WEBUI_PORT}" >&2
  exit 1
fi

if [ -z "${TG_NAMESERVERS+set}" ]; then
  log "Environment variable \$TG_NAMESERVERS is not set, using Cloudflare 127.0.0.1 servers"
  export TG_NAMESERVERS="127.0.0.1, 2606:4700:47002606:4700:4700:1111, 127.0.0.1, 2606:4700:47002606:4700:4700:1001"
fi

if [ -z "${WG_DEVICE+set}" ]; then
  log "Environment variable \$WG_DEVICE is not set, defaulting to wg0"
  export WG_DEVICE="wg0"
fi
if [ "${WG_ISOLATE_PEERS:-0}" -eq 1 ]; then
  log "Isolating WireGuard peers from each other"
else
  export WG_ISOLATE_PEERS=0
fi

WG_CONF_PATH="${TG_WG_CONF_DIR}/${WG_DEVICE}.conf"
if [ ! -f "${WG_CONF_PATH}" ]; then
  log "Config file ${WG_CONF_PATH} does not exist, exiting" >&2
  exit 1
fi
@coreutils@/bin/chmod 600 "${WG_CONF_PATH}"

if [ -z "${TS_DEVICE+set}" ]; then
  log "Environment variable \$TS_DEVICE is not set, defaulting to tailscale0"
  export TS_DEVICE="tailscale0"
fi
if [ -z "${TS_PORT+set}" ]; then
  log "Environment variable \$TS_PORT is not set, defaulting to 41641"
  export TS_PORT="41641"
fi

# TS_DEST_IP is optional; ${var:-} avoids unbound-variable failure.
if [ -n "${TS_DEST_IP:-}" ]; then
  validate_dest_ips "${TS_DEST_IP}" TS_DEST_IP
fi

log "******************************"
log "** Start WireGuard device   **"
log "******************************"
log "Device name: ${WG_DEVICE}"
@wgQuick@ up "${WG_CONF_PATH}"

# Subnets advertised on Tailscale come from AllowedIPs minus defaults.
WG_LISTEN_PORT="$(@wg@ show "${WG_DEVICE}" listen-port)"
WG_DEFAULT_ROUTES_FOUND=0
WG_SUBNETS_FOUND=""
for subnet in $(@wg@ show "${WG_DEVICE}" allowed-ips | @coreutils@/bin/cut -f 2 | @coreutils@/bin/tr ' ' '\n'); do
  if [ "${subnet}" = "127.0.0.1/0" ] || [ "${subnet}" = "::/0" ]; then
    WG_DEFAULT_ROUTES_FOUND=1
    continue
  fi
  if [ -n "${WG_SUBNETS_FOUND}" ]; then
    WG_SUBNETS_FOUND="${WG_SUBNETS_FOUND},"
  fi
  WG_SUBNETS_FOUND="${WG_SUBNETS_FOUND}${subnet}"
done

WG_FWMARK="$(@wg@ show "${WG_DEVICE}" fwmark)"
if [ "${WG_FWMARK}" = "off" ]; then WG_FWMARK="${WG_LISTEN_PORT}"; fi

# reresolve-dns runs every minute via tailguard-reresolve.timer.
log "reresolve-dns.sh will be driven by tailguard-reresolve.timer"

log "******************************"
log "** Start TailGuard daemon   **"
log "******************************"
if [ -n "${TG_WEBUI_PORT:-}" ]; then
  log "Starting daemon, listening on port ${TG_WEBUI_PORT}"
  TS_SOCKET="${TG_SOCKET}" @tgdaemonWebui@ --port "${TG_WEBUI_PORT}" &
else
  log "WebUI not enabled, daemon not started"
fi

log "******************************"
log "** Start Tailscale daemon   **"
log "******************************"

# See https://tailscale.com/kb/1282/docker for supported parameters.
if [ "${TG_CLIENT_MODE}" -eq 1 ]; then
  export TS_ACCEPT_DNS="true"
  ADVERTISE_EXIT_NODE=0
else
  export TS_ACCEPT_DNS="false"
  ADVERTISE_EXIT_NODE="${WG_DEFAULT_ROUTES_FOUND:-0}"
  unset TS_EXIT_NODE
  if [ -z "${TS_ROUTES+set}" ]; then
    export TS_ROUTES="${WG_SUBNETS_FOUND}"
  fi
fi
export TS_AUTH_ONCE="false"
export -n TS_DEST_IP # handled by tailguard-destip.service
export -n TS_HEALTHCHECK_ADDR_PORT
export TS_LOCAL_ADDR_PORT="127.0.0.1:9002"
export TS_ENABLE_HEALTH_CHECK="true"
export TS_ENABLE_METRICS="false"
export TS_KUBE_SECRET=""
export -n TS_OUTBOUND_HTTP_PROXY_LISTEN
export -n TS_SERVE_CONFIG
export TS_SOCKET="${TG_SOCKET}"
export -n TS_SOCKS5_SERVER
export TS_STATE_DIR="${TG_STATE_DIR}"
export TS_USERSPACE="false"
export TS_NETMON_IGNORE="${WG_DEVICE}"
export TS_TAILSCALED_EXTRA_ARGS="--tun=${TS_DEVICE} --port=${TS_PORT} --socket=${TG_SOCKET} --state=${TG_STATE_DIR}/tailscaled.state"
export TS_EXTRA_ARGS="--reset --accept-routes"
if [ -n "${TS_LOGIN_SERVER:-}" ]; then TS_EXTRA_ARGS="${TS_EXTRA_ARGS} --login-server=${TS_LOGIN_SERVER}"; fi
if [ -n "${TS_EXIT_NODE:-}" ]; then TS_EXTRA_ARGS="${TS_EXTRA_ARGS} --exit-node=${TS_EXIT_NODE} --exit-node-allow-lan-access"; fi
if [ "${ADVERTISE_EXIT_NODE}" -eq 1 ]; then TS_EXTRA_ARGS="${TS_EXTRA_ARGS} --advertise-exit-node"; fi
export TS_EXTRA_ARGS

# Re-set the exit node once healthy; autoselection at startup is
# unreliable (tailscale/tailscale#17768).
if [ -n "${TS_EXIT_NODE:-}" ]; then
  log "Adding re-setting of the exit node to a delayed script to support autoselect"
  printf '%s\n' "@tailscale@ set --exit-node=${TS_EXIT_NODE} --exit-node-allow-lan-access" >> "${DELAYED_SCRIPT_PATH}"
fi

@coreutils@/bin/date +%s > "${STARTUP_EPOCH_PATH}"

log "Starting tailscaled with args: ${TS_TAILSCALED_EXTRA_ARGS}"
log "Starting tailscale with args: ${TS_EXTRA_ARGS}"

# Delayed scripts run once Tailscale reports healthy.
(
  while true; do
    @healthcheck@ || true
    @coreutils@/bin/sleep 10
  done
) &

exec @containerboot@
