{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.my.system.knowledgebase;

  # Vault and plugin directories NoteDiscovery reads from. The shipped
  # config.yaml defaults these to relative paths (`./data`, `./plugins`), which
  # would land outside the StateDirectory (and fail under ProtectSystem=strict),
  # so the module points them into the StateDirectory explicitly. Users steer
  # other paths through `settings` if they really need to.
  notesDir = "/var/lib/notediscovery/notes";
  pluginsDir = "/var/lib/notediscovery/plugins";

  # Defaults the module owns. `settings` is merged on top, so a free-form entry
  # always wins and the module never silently overrides it. NoteDiscovery reads
  # every key from the environment at startup (see backend/main.py); any key it
  # does not recognise still lands in the environment file and is ignored.
  defaultSettings = {
    HOST = cfg.host;
    PORT = toString cfg.port;
    NOTES_DIR = notesDir;
    PLUGINS_DIR = pluginsDir;
    APP_NAME = "NoteDiscovery";
  };

  envFileLines = lib.mapAttrsToList (name: value: "${name}=${toString value}") (
    defaultSettings // cfg.settings
  );

  environmentFile = pkgs.writeText "notediscovery-env" ''
    ${lib.concatStringsSep "\n" envFileLines}
  '';
in
{
  options.my.system.knowledgebase = {
    enable = lib.mkEnableOption "Whether to enable the knowledgebase (NoteDiscovery) server.";

    host = lib.mkOption {
      type = lib.types.str;
      description = "Host NoteDiscovery binds to. Passed to the server as HOST.";
      default = "[IP_ADDRESS]";
    };

    port = lib.mkOption {
      type = lib.types.port;
      description = "Port NoteDiscovery listens on. Passed to the server as PORT.";
      default = 8000;
    };

    environmentFiles = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      description = ''
        Extra environment files read by the service before the generated
        settings file. Use this to inject secrets (for example the NoteDiscovery
        password or API key) without placing them in the Nix store. Values here
        override the generated `settings` on key collisions.
      '';
      default = [ ];
    };

    configFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      description = ''
        Path to the `config.yaml` NoteDiscovery reads at startup. Leave at
        `null` to use the config shipped in the package, where everything comes
        from `settings` and `environmentFiles`.

        Reach for this when you need a setting NoteDiscovery only accepts from
        the file, for example `server.allowed_origins` or `server.debug`. Any
        path works, including one outside the Nix store, so it can be edited
        without rebuilding the system or exposed through SOPS.
      '';
      default = null;
    };

    settings = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      description = ''
        Free-form NoteDiscovery settings, passed to the server as environment
        variables at startup. The module sets `HOST`, `PORT`, `NOTES_DIR`,
        `PLUGINS_DIR` and `APP_NAME` by default; anything here overrides them.
        Use this for anything the module does not model explicitly, for example:

        - `MCP_ENABLED = "true"` to serve MCP over Streamable HTTP on `/mcp`
          (NoteDiscovery only enables the route when an API key is configured,
          supply it through `environmentFiles`)
        - `DEFAULT_THEME` for the browser default theme
        - `UPLOAD_MAX_IMAGE_MB` and friends to raise the upload size limits

        Values are written verbatim. The generated file lands in the Nix store,
        so secrets do not belong here; use `environmentFiles` for those.
      '';
      default = { };
    };
  };

  config = lib.mkIf cfg.enable {
    # systemd creates the StateDirectory, but not the notes and plugins
    # subdirectories ReadWritePaths points at: a missing one aborts the unit
    # with status 226/NAMESPACE. Ownership is left to the service so tmpfiles
    # never resolves a user systemd already manages through StateDirectory.
    systemd.tmpfiles.rules = map (dir: "d ${dir} 0700 -") [
      notesDir
      pluginsDir
    ];

    systemd.services.notediscovery = {
      description = "NoteDiscovery - self-hosted markdown knowledge base";
      after = [
        "network.target"
        "systemd-tmpfiles-setup.service"
      ];
      wants = [
        "network.target"
        # tmpfiles creates the ReadWritePaths directories before the namespace.
        "systemd-tmpfiles-setup.service"
      ];
      wantedBy = [ "multi-user.target" ];

      serviceConfig = {
        ExecStart = lib.getExe pkgs.my.notediscovery;
        Restart = "on-failure";
        RestartSec = 5;
        # Read by both backend.main and the run script; left unset so they keep
        # resolving the config shipped inside the package when unset.
        Environment = lib.optional (cfg.configFile != null) "NOTEDISCOVERY_CONFIG=${cfg.configFile}";
        # User-supplied files first so they can override the generated settings;
        # the generated file last for the module-owned defaults.
        EnvironmentFile = cfg.environmentFiles ++ [ environmentFile ];
        StateDirectory = "notediscovery";
        ReadWritePaths = [
          notesDir
          pluginsDir
        ];
        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectHostname = true;
        ProtectClock = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        ProtectProc = "invisible";
        ProtectKernelLogs = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        RemoveIPC = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "~@clock"
          "~@cpu-emulation"
          "~@debug"
          "~@module"
          "~@mount"
          "~@obsolete"
          "~@privileged"
          "~@raw-io"
          "~@reboot"
          "~@resources"
          "~@swap"
        ];
        CapabilityBoundingSet = "";
        DevicePolicy = "closed";
        # Notes hold secrets, so keep them out of the 0022 default.
        UMask = "0077";
      };
    };
  };
}