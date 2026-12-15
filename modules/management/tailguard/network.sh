#!/bin/sh
# Network adjustments, adapted from upstream bin/entrypoint.sh.
# They need values that only exist after wg-quick up (listen port,
# fwmark), so they run as tailguard-network.service ordered after
# tailguard.service instead of ExecStartPre. Idempotent: existing
# chains/rules are reused, missing ones are created.
# @...@ placeholders are substituted by tailguard/default.nix (replaceVars).
# All tools are absolute paths; no PATH lookup is needed.
set -eu

WG_DEVICE="@tgWireguardDevice@"
TS_DEVICE="@tgTailscaleDevice@"
WG_ISOLATE_PEERS="@tgIsolatePeers@"
TG_EXPOSE_HOST="@tgExposeHost@"
TG_WEBUI_PORT="@tgWebuiPort@"
TG_NAMESERVERS="@tgNameservers@"
# Top 8 bits; unused by Tailscale and wg-quick (upstream).
WG_FORWARD_MARK="0x1000000/0xff000000"

IP="@iproute2@/bin/ip"
IPT="@iptables@/bin/iptables"
IPT6="@iptables@/bin/ip6tables"
ETCH="@ethtool@/bin/ethtool"
RC="@openresolv@/bin/resolvconf"
WG="@wireguardTools@/bin/wg"
IPCALC="@ipcalc@"
COREUTILS="@coreutils@"
GNUSED="@gnused@"
GREP="@gnugrep@"

# Wait up to 60s for the WireGuard device created by the entrypoint.
_up=""
_i=0
while [ "${_i}" -lt 60 ]; do
  if "${WG}" show "${WG_DEVICE}" listen-port >/dev/null 2>&1; then _up=1; break; fi
  _i=$((_i + 1))
  "${COREUTILS}/bin/sleep" 1
done
if [ -z "${_up}" ]; then
  printf 'tailguard-network: WireGuard device %s did not come up\n' "${WG_DEVICE}" >&2
  exit 1
fi
WG_LISTEN_PORT="$("${WG}" show "${WG_DEVICE}" listen-port)"
WG_FWMARK="$("${WG}" show "${WG_DEVICE}" fwmark)"
if [ "${WG_FWMARK}" = "off" ]; then WG_FWMARK="${WG_LISTEN_PORT}"; fi

# ethtool GRO workaround for the default-route device.
NETDEV="$("${IP}" -o -4 route show default 2>/dev/null | "${COREUTILS}/bin/cut" -f 5 -d " ")" || NETDEV=""
if [ -z "${NETDEV}" ]; then
  NETDEV="$("${IP}" -o -6 route show default 2>/dev/null | "${COREUTILS}/bin/cut" -f 5 -d " ")" || NETDEV=""
fi
if [ -n "${NETDEV}" ] && "${ETCH}" -k "${NETDEV}" 2>/dev/null | "${GREP}/bin/grep" -q rx-udp-gro-forwarding; then
  "${ETCH}" -K "${NETDEV}" rx-udp-gro-forwarding on rx-gro-list off || true
fi

# resolvconf bootstrap with the existing /etc/resolv.conf.
RUNTIME_RESOLV="$("${COREUTILS}/bin/cat" /etc/resolv.conf 2>/dev/null)" || RUNTIME_RESOLV=""
"${RC}" -u || true
if [ -n "${RUNTIME_RESOLV}" ]; then
  printf '%s\n' "${RUNTIME_RESOLV}" | "${RC}" -a eth0 || true
fi

# Fallback nameserver routes: add a host route per nameserver, then
# register it with resolvconf for the WireGuard interface.
for nameserver in $(printf '%s' "${TG_NAMESERVERS}" | "${COREUTILS}/bin/tr" ',' '\n' | "${GNUSED}/bin/sed" -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d'); do
  if ! "${IPCALC}" -s -c "${nameserver}" >/dev/null 2>&1; then
    continue
  elif [ -n "$("${IP}" -4 route show default 2>/dev/null)" ] && "${IPCALC}" -s -c -4 "${nameserver}" >/dev/null 2>&1; then
    route="$("${IP}" -4 route show default)"
    case "${route}" in
      default\ *)
        "${IP}" route replace "${nameserver}${route#default}" || true
        ;;
    esac
  elif [ -n "$("${IP}" -6 route show default 2>/dev/null)" ] && "${IPCALC}" -s -c -6 "${nameserver}" >/dev/null 2>&1; then
    route="$("${IP}" -6 route show default)"
    case "${route}" in
      default\ *)
        "${IP}" route replace "${nameserver}${route#default}" || true
        ;;
    esac
  else
    continue
  fi
  ("${RC}" -l "${WG_DEVICE}" 2>/dev/null; printf 'nameserver %s\n' "${nameserver}") | "${GREP}/bin/grep" -v '^#' | "${RC}" -a "${WG_DEVICE}" || true
done
"${RC}" -d eth0 || true

# Idempotent rule ensure: check first, append only when missing.
ensure_rule() {
  # $1 = iptables binary; rest = rule arguments (optional leading -t table)
  _bin="$1"; shift
  _table=""
  if [ "${1:-}" = "-t" ]; then _table="$2"; shift 2; fi
  if [ -n "${_table}" ]; then
    if ! "${_bin}" -t "${_table}" -C "$@" 2>/dev/null; then
      "${_bin}" -t "${_table}" -A "$@" || true
    fi
  elif ! "${_bin}" -C "$@" 2>/dev/null; then
    "${_bin}" -A "$@" || true
  fi
}

# Upstream firewall layout: tg-input/tg-forward/tg-postrouting chains
# plus builtins. INPUT/FORWARD default DROP; NixOS firewall rules
# are applied separately.
for fam in iptables ip6tables; do
  case "${fam}" in
    iptables) _bin="${IPT}" ;;
    *) _bin="${IPT6}" ;;
  esac
  "${_bin}" -N tg-input 2>/dev/null || true
  "${_bin}" -N tg-forward 2>/dev/null || true
  "${_bin}" -t nat -N tg-postrouting 2>/dev/null || true
  ensure_rule "${_bin}" INPUT -i lo -j ACCEPT
  ensure_rule "${_bin}" INPUT -p udp --dport "${WG_LISTEN_PORT}" -j ACCEPT
  ensure_rule "${_bin}" INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
  if [ -n "${TG_WEBUI_PORT}" ]; then
    ensure_rule "${_bin}" tg-input -i "${WG_DEVICE}" -p tcp --dport "${TG_WEBUI_PORT}" -j ACCEPT
    ensure_rule "${_bin}" tg-input -i "${TS_DEVICE}" -p tcp --dport "${TG_WEBUI_PORT}" -j ACCEPT
  fi
  if [ "${TG_EXPOSE_HOST}" -eq 1 ]; then
    ensure_rule "${_bin}" tg-input -i "${WG_DEVICE}" -j ACCEPT
    ensure_rule "${_bin}" tg-input -i "${TS_DEVICE}" -j ACCEPT
  else
    ensure_rule "${_bin}" tg-input -i "${TS_DEVICE}" -m state --state ESTABLISHED,RELATED -j ACCEPT
    ensure_rule "${_bin}" tg-input -i "${TS_DEVICE}" -j DROP
  fi
  if [ "${WG_ISOLATE_PEERS}" -ne 1 ]; then
    ensure_rule "${_bin}" tg-forward -i "${WG_DEVICE}" -o "${WG_DEVICE}" -j ACCEPT
  fi
  ensure_rule "${_bin}" tg-forward -i "${WG_DEVICE}" ! -o "${TS_DEVICE}" -j DROP
  ensure_rule "${_bin}" tg-forward -i "${TS_DEVICE}" ! -o "${WG_DEVICE}" -j DROP
  ensure_rule "${_bin}" tg-forward -i "${WG_DEVICE}" -j MARK --set-xmark "${WG_FORWARD_MARK}"
  ensure_rule "${_bin}" -t nat tg-postrouting -m mark --mark "${WG_FORWARD_MARK}" -j MASQUERADE
  ensure_rule "${_bin}" -t mangle FORWARD -o "${WG_DEVICE}" -p tcp -m tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
  ensure_rule "${_bin}" -t mangle FORWARD -o "${TS_DEVICE}" -p tcp -m tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
  ensure_rule "${_bin}" -t mangle POSTROUTING -p udp -m mark --mark "${WG_FWMARK}" -j CONNMARK --save-mark
  ensure_rule "${_bin}" -t mangle PREROUTING -p udp -j CONNMARK --restore-mark
done

# IPv4-specific INPUT accepts (icmp types differ per family).
ensure_rule "${IPT}" INPUT -p icmp --icmp-type destination-unreachable -j ACCEPT
ensure_rule "${IPT}" INPUT -p icmp --icmp-type time-exceeded -j ACCEPT
ensure_rule "${IPT}" INPUT -p icmp --icmp-type parameter-problem -j ACCEPT
# IPv6-specific INPUT rules.
ensure_rule "${IPT6}" INPUT -p ipv6-icmp --icmpv6-type echo-request -j DROP
ensure_rule "${IPT6}" INPUT -p ipv6-icmp --icmpv6-type redirect -j DROP
ensure_rule "${IPT6}" INPUT -p ipv6-icmp -j ACCEPT

# Enforce tg-* chains at the head of the builtin chains.
enforce_chain() {
  # $1 = binary, $2 = builtin, $3 = tg chain; rest = table args
  _bin="$1"; _chain="$2"; _tg="$3"; shift 3
  if ! "${_bin}" "$@" -C "${_chain}" -j "${_tg}" 2>/dev/null; then
    "${_bin}" "$@" -I "${_chain}" 1 -j "${_tg}" || true
  fi
}
for fam in iptables ip6tables; do
  case "${fam}" in
    iptables) _bin="${IPT}" ;;
    *) _bin="${IPT6}" ;;
  esac
  enforce_chain "${_bin}" INPUT tg-input
  enforce_chain "${_bin}" FORWARD tg-forward
  enforce_chain "${_bin}" POSTROUTING tg-postrouting -t nat
  "${_bin}" -P INPUT DROP || true
  "${_bin}" -P FORWARD DROP || true
done

# Tailscale routing-table rules for the WireGuard fwmark.
"${IP}" -4 rule add not from all fwmark "${WG_FWMARK}" lookup 52 pref 5270 2>/dev/null || true
"${IP}" -6 rule add not from all fwmark "${WG_FWMARK}" lookup 52 pref 5270 2>/dev/null || true
