#!/bin/sh
# TailGuard health loop body, adapted from upstream bin/healthcheck.sh.
# Firewall enforcement and TS_DEST_IP DNAT belong to the NixOS
# module's tailguard-network/tailguard-destip services; this script
# only tracks Tailscale health and runs delayed scripts.
# @...@ placeholders are substituted by tailguard/default.nix (replaceVars).
# DELAYED_SCRIPT_PATH must match entrypoint.sh.
set -eu

DELAYED_SCRIPT_PATH="@tgStateDir@/.delayed-script.sh"
HEALTHY_EPOCH_PATH="@tgStateDir@/.healthy-epoch"

# Check Tailscale health using the health check endpoint.
HEALTHZ_CODE="$(@curl@ -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:9002/healthz")"
printf 'Tailscale health endpoint returned response code: %s\n' "${HEALTHZ_CODE}"
if [ "${HEALTHZ_CODE}" != "200" ]; then
  @coreutils@/bin/rm -f "${HEALTHY_EPOCH_PATH}"
  exit 1
fi

# Record the healthy epoch to file for reference.
if [ ! -f "${HEALTHY_EPOCH_PATH}" ]; then
  @coreutils@/bin/date +%s > "${HEALTHY_EPOCH_PATH}"
fi

# Run delayed script if present, generally created by the entrypoint.
# Atomically claim it so overlapping healthchecks cannot double-run.
RUNNING_SCRIPT_PATH="${DELAYED_SCRIPT_PATH}.running"
if @coreutils@/bin/mv "${DELAYED_SCRIPT_PATH}" "${RUNNING_SCRIPT_PATH}" 2>/dev/null; then
  printf 'Executing delayed script on a healthy Tailscale:\n'
  while IFS= read -r line; do
    if [ -n "${line}" ]; then printf '[#] %s\n' "${line}"; fi
  done < "${RUNNING_SCRIPT_PATH}"

  if @sh@ "${RUNNING_SCRIPT_PATH}"; then
    @coreutils@/bin/rm -f "${RUNNING_SCRIPT_PATH}"
  else
    printf 'Delayed script failed, leaving it in place for retry\n' >&2
    @coreutils@/bin/mv "${RUNNING_SCRIPT_PATH}" "${DELAYED_SCRIPT_PATH}"
  fi
fi
