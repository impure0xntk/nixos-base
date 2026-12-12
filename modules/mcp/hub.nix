# MCP hub backed by agentgateway (https://github.com/agentgateway/agentgateway).
# agentgateway is configured as a static file: gateways.default.port plus
# one route per group at /groups/<group>/mcp, whose MCP backends hold the
# group's servers as targets. The file is generated at service start from
# the per-server JSON configs under my.system.mcp.servers (each server JSON
# is { url, bearer_token? } for HTTP targets or { command, args?, env? }
# for stdio targets), so no registration RPC is needed. Only MCP is used;
# LLM/A2A/UI are omitted entirely.
#
# Need mcp-server-nix as overlays, NOT module.
# Because module generates json file on build, so it's not possible to use it as Nix home-manager configuration.

{
  config,
  pkgs,
  lib,
  ...
}:
with lib;
with lib.types;
let
  cfg = config.my.system.mcp;
  workingDirectory = "/var/lib/agentgateway";
  environmentVariablesForProxy = lib.optionals (config.my.system.networks.proxy != "") [
    "https_proxy=${config.my.system.networks.proxy}"
    "HTTPS_PROXY=${config.my.system.networks.proxy}"
  ];

  # Manifest of "group<TAB>server<TAB>configFile" rows. A server may
  # appear in several groups, so rows are per (group, server) pair and
  # keep the file per group to avoid dedup by attr name.
  serverManifest = pkgs.writeText "agentgateway-servers.tsv" (
    lib.concatStringsSep "\n" (
      lib.flatten (
        lib.mapAttrsToList (
          groupName: groupConfig:
          lib.mapAttrsToList (
            serverName: serverConfig: "${groupName}\t${serverName}\t${serverConfig.configFile}"
          ) (groupConfig.configFiles or { })
        ) cfg.serverGroupFiles
      )
    )
    + "\n"
  );

  # Group to server mapping information
  groupMapping = lib.flip lib.mapAttrs cfg.serverGroupFiles (
    groupName: groupConfig: builtins.attrNames (groupConfig.configFiles or { })
  );

  # Generate group mapping file as derivation
  groupMappingFile = pkgs.writeText "agentgateway-group-mapping.json" (builtins.toJSON groupMapping);

  jqFilter = pkgs.writeText "agentgateway-transform.jq" ''
    def stdio_target:
      {
        name: $name,
        stdio: (
          { cmd: .command }
          + (if has("args") then { args: .args } else { } end)
          + (if has("env") then { env: .env } else { } end)
        )
      };
    def http_target:
      { name: $name, mcp: { host: .url } }
      + (
        if has("bearer_token") then
          { policies: { backendAuth: { key: .bearer_token } } }
        else
          { }
        end
      );
    if has("url") then
      http_target
    elif has("command") then
      stdio_target
    else
      empty
    end
  '';

  # Auxiliary listeners are pinned off unconditionally: several hubs
  # often share one network namespace (host + containers) and the
  # fixed default ports collide there, and nothing here uses
  # admin/stats/readiness. There is intentionally no option to
  # re-enable them; add one only together with a use case.
  auxiliaryListenersOff = {
    adminAddr = "off";
    statsAddr = "off";
    readinessAddr = "off";
  };

  # Generates the route config at start (so it tracks the store paths of
  # the server JSON files) and execs the gateway. Multi-target routes
  # prefix tool names with "<target>_<tool>". All routes are stateless
  # (statefulMode defaults to stateful upstream): no session is kept
  # across requests, so restarts and parallel hubs need no shared
  # session state. There is intentionally no option to re-enable
  # stateful mode; add one only together with a use case that needs
  # cross-request sessions.
  launcher = pkgs.writeShellApplication {
    name = "agentgateway-hub";
    runtimeInputs = with pkgs; [
      coreutils
      jq
    ];
    excludeShellChecks = [
      "SC2016"
      "SC2155"
    ];
    text = ''
      set -eu
      state="/var/lib/agentgateway"
      config="$state/config.json"
      manifest="${serverManifest}"
      mapping="${groupMappingFile}"
      agentgateway="${lib.getExe pkgs.my.agentgateway}"

      # Persisted session key: stateless routes ignore it, but the
      # gateway warns at startup when no key is configured, so keep
      # the key to silence that without reintroducing stateful
      # sessions. A fresh key per start would be as good here, but
      # persisting it keeps the warning path identical to before.
      if [ ! -s "$state/session.key" ]; then
        umask 077
        head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$state/session.key.tmp"
        chmod 600 "$state/session.key.tmp"
        mv "$state/session.key.tmp" "$state/session.key"
      fi
      export SESSION_KEY="$(cat "$state/session.key")"

      tmp="$(mktemp)"
      jq -n --argjson port ${builtins.toString cfg.hub.port} \
        --argjson aux '${builtins.toJSON auxiliaryListenersOff}' \
        '{ config: ({ storage: { mode: "readOnly" } } + $aux), gateways: { default: { port: $port } }, routes: [] }' \
        > "$tmp"

      mapfile -t groups < <(jq -r 'keys[]' "$mapping")
      for group in "''${groups[@]}"; do
        targets="$(mktemp)"
        echo '[]' > "$targets"
        while IFS=$'\t' read -r row_group row_server row_file; do
          [ "$row_group" = "$group" ] || continue
          [ -n "$row_file" ] || continue
          target="$(jq -c --arg name "$row_server" -f ${jqFilter} "$row_file")"
          [ -n "$target" ] || continue
          jq --argjson target "$target" '. + [$target]' "$targets" > "$targets.next"
          mv "$targets.next" "$targets"
        done < "$manifest"
        if [ "$(jq 'length' "$targets")" -gt 0 ]; then
          route="$(jq -n --arg group "$group" --argjson targets "$(cat "$targets")" \
            '{ name: ("groups-" + $group), matches: [{ path: { pathPrefix: ("/groups/" + $group + "/mcp") } }], policies: { timeout: { backendRequestTimeout: "120s" } }, backends: [{ mcp: { statefulMode: "stateless", targets: $targets } }] }')"
          jq --argjson route "$route" '.routes += [$route]' "$tmp" > "$tmp.next"
          mv "$tmp.next" "$tmp"
        fi
        rm -f "$targets"
      done

      jq 'if (.routes | length) == 0 then del(.routes) else . end' "$tmp" > "$config.tmp"
      rm -f "$tmp"
      # Fail loudly on an invalid generated config instead of
      # serving per-group 500s from a half-broken gateway.
      "$agentgateway" --validate-only -f "$config.tmp"
      mv "$config.tmp" "$config"

      exec "$agentgateway" -f "$config"
    '';
  };
in
{
  options.my.system.mcp.hub = {
    enable = mkEnableOption "Whether to enable MCP hub (agentgateway).";
    host = mkOption {
      type = str;
      description = "Host for MCP hub server. Informational only: the gateway binds all interfaces on the configured port.";
      default = "<SECRET_2>";
    };
    port = mkOption {
      description = "Port number of MCP hub";
      type = number;
      default = 3001;
    };
    user = lib.mkOption {
      type = types.str;
      default = "agentgateway";
      description = "User account under which agentgateway run";
    };
    group = lib.mkOption {
      type = types.str;
      default = "agentgateway";
      description = "Group under which agentgateway run";
    };
    environmentFiles = mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = "List of environment files to source before starting agentgateway.";
    };
  };

  config = lib.mkIf config.my.system.mcp.hub.enable {
    # For CLI
    environment.systemPackages = [
      pkgs.my.agentgateway
    ];

    # Create agentgateway user and group
    users.users."agentgateway" = {
      group = "agentgateway";
      isSystemUser = true;
      home = workingDirectory;
      createHome = true;
    };
    users.groups."agentgateway" = { };

    systemd.services."agentgateway" = {
      description = "agentgateway MCP hub";
      startLimitIntervalSec = 240;
      startLimitBurst = 5;
      serviceConfig = {
        User = cfg.hub.user;
        Group = cfg.hub.group;
        WorkingDirectory = workingDirectory;
        ExecStart = "${launcher}/bin/agentgateway-hub";
        Environment = environmentVariablesForProxy ++ [
          # stdio children are spawned by the gateway with PATH lookup,
          # so the runtimes servers commonly use must be on PATH.
          "PATH=${
            lib.makeBinPath [
              pkgs.nodejs
              pkgs.python3
              pkgs.uv
              pkgs.go
            ]
          }:/run/current-system/sw/bin:/usr/bin:/bin"
        ];
        EnvironmentFile = cfg.hub.environmentFiles;
        Restart = "on-failure";
        RestartSec = 5;
        StateDirectory = "agentgateway";
        StandardOutput = "journal";
        StandardError = "journal";
      };
      wantedBy = [ "multi-user.target" ];
    };
  };
}
