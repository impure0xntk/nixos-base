#!/bin/sh
# Re-resolve WireGuard DNS endpoints. Adapted from wireguard-tools
# contrib/reresolve-dns; the upstream script lives in wgToolsSrc
# and is passed in as @reresolveDns@ by tailguard/default.nix.
# @...@ placeholders are substituted by tailguard/default.nix (replaceVars).
set -eu

exec "@reresolveDns@" "@tgWgConfDir@/${1:?usage: tailguard-reresolve <device>}.conf"
