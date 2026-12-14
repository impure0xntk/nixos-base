#!/bin/sh
# TS_DEST_IP DNAT rules, adapted from upstream bin/healthcheck.sh.
# @...@ placeholders are substituted by tailguard/default.nix (replaceVars).
set -eu

TS_SOCKET_PATH="@tgSocketPath@"
TG_DEST_IPS="@tgDestIps@"

# Comma-separated list items, trimmed and non-empty only.
list_items() {
  printf '%s' "$1" | @coreutils@/bin/tr ',' '\n' |
    @gnused@/bin/sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d'
}

# tailscaled may need time to log in before it owns addresses.
_ts4=""
_ts6=""
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
  if [ -z "${_ts4}" ]; then
    _ts4="$(@tailscale@ --socket="${TS_SOCKET_PATH}" ip -4 2>/dev/null)" || _ts4=""
  fi
  if [ -z "${_ts6}" ]; then
    _ts6="$(@tailscale@ --socket="${TS_SOCKET_PATH}" ip -6 2>/dev/null)" || _ts6=""
  fi
  if [ -n "${_ts4}" ] && [ -n "${_ts6}" ]; then break; fi
  @coreutils@/bin/sleep 2
done

# Idempotent DNAT: reuse an existing rule, add only when missing.
ensure_dnat() {
  # $1 = iptables binary, $2 = tailscale address, $3 = destination
  if ! "$1" -t nat -C PREROUTING -d "$2" -j DNAT --to-destination "$3" 2>/dev/null; then
    printf 'Forwarding Tailscale address %s to %s\n' "$2" "$3"
    "$1" -t nat -A PREROUTING -d "$2" -j DNAT --to-destination "$3" || true
  fi
}

for dest_ip in $(list_items "${TG_DEST_IPS}"); do
  if [ -n "${_ts4}" ] && @ipcalc@ -s -c -4 "${dest_ip}" >/dev/null 2>&1; then
    ensure_dnat "@iptables@" "${_ts4}" "${dest_ip}"
  fi
  if [ -n "${_ts6}" ] && @ipcalc@ -s -c -6 "${dest_ip}" >/dev/null 2>&1; then
    ensure_dnat "@ip6tables@" "${_ts6}" "${dest_ip}"
  fi
done
