{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.my.system.knowledgebase;
  vcs = cfg.versionControl;

  # Vault and plugin directories NoteDiscovery reads from. The shipped
  # config.yaml defaults these to relative paths (`./data`, `./plugins`), which
  # would land outside the StateDirectory (and fail under ProtectSystem=strict),
  # so the module points them into the StateDirectory explicitly. Users steer
  # other paths through `settings` if they really need to.
  notesDir = "/var/lib/notediscovery/notes";
  pluginsDir = "/var/lib/notediscovery/plugins";

  vcsUnit = "notediscovery-vcs";

  # `-c` keeps the whole run self-contained: neither unit is DynamicUser, so
  # git must be told the root-owned vault is fine, and the identity has to ride
  # along because there is no HOME with a gitconfig inside the sandbox.
  gitCommonArgs = [
    "-c"
    "safe.directory=${notesDir}"
    "-c"
    "user.name=${vcs.author.name}"
    "-c"
    "user.email=${vcs.author.email}"
  ];

  # Rendered once for every git invocation inside the script; escaping here
  # keeps the shell string free of author-supplied quoting.
  gitArgs = lib.concatStringsSep " " (map lib.escapeShellArg gitCommonArgs);

  # Host keys are pinned explicitly because `accept-new` would need a writable
  # HOME inside the sandbox to record them.
  sshCommand = lib.concatStringsSep " " (
    [ (lib.escapeShellArg "${lib.getBin pkgs.openssh}/bin/ssh") ]
    ++ lib.optionals (vcs.sshKeyFile != null) [
      "-i"
      lib.escapeShellArg
      vcs.sshKeyFile
      "-o"
      "IdentitiesOnly=yes"
    ]
    ++ lib.optionals (vcs.sshKnownHostsFile != null) [
      "-o"
      lib.escapeShellArg
      "UserKnownHostsFile=${vcs.sshKnownHostsFile}"
      "-o"
      "StrictHostKeyChecking=yes"
    ]
  );

  snapshotScript = pkgs.writeShellScript "notediscovery-vcs-snapshot" ''
    set -eu

    git_bin=${lib.getBin pkgs.git}/bin/git
    cd ${notesDir}

    if [ ! -d .git ]; then
      "$git_bin" ${gitArgs} init -q -b ${lib.escapeShellArg vcs.branch}
    fi

    "$git_bin" ${gitArgs} add -A

    # NoteDiscovery has no quiesce hook, so a commit can catch a half-written
    # autosave. That is fine for a snapshot: the next run records the finished
    # note, and every committed state stays restorable either way.
    if [ -z "$("$git_bin" ${gitArgs} status --porcelain)" ]; then
      echo "notediscovery-vcs: nothing to snapshot"
    else
      "$git_bin" ${gitArgs} commit -q -m "snapshot $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    fi

    ${lib.optionalString vcs.push ''
      GIT_SSH_COMMAND=${lib.escapeShellArg sshCommand}
      export GIT_SSH_COMMAND

      if "$git_bin" ${gitArgs} remote get-url origin >/dev/null 2>&1; then
        "$git_bin" ${gitArgs} remote set-url origin ${lib.escapeShellArg vcs.remote}
      else
        "$git_bin" ${gitArgs} remote add origin ${lib.escapeShellArg vcs.remote}
      fi
      "$git_bin" ${gitArgs} push origin ${lib.escapeShellArg vcs.branch}
    ''}
  '';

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

    versionControl = {
      enable = lib.mkEnableOption ''
        Whether to snapshot the vault into a git repository.

        The commits land in the same directory NoteDiscovery writes to, so the
        history sits next to the data instead of in a copy, and any restore is
        a plain `git checkout` away. NoteDiscovery never sees the repository:
        its scanner skips directories starting with a dot (see
        `scan_notes_fast_walk` in backend/utils.py), so `.git/` stays out of
        the note list, the search index and any export.

        The service stays as hardened as the NoteDiscovery unit itself; only
        the vault is writable. Trigger a run manually with
        `systemctl start ${vcsUnit}.service`.
      '';

      branch = lib.mkOption {
        type = lib.types.str;
        description = "Branch the snapshots are committed to.";
        default = "main";
      };

      schedule = lib.mkOption {
        type = lib.types.str;
        description = ''
          systemd calendar expression for the snapshot timer. NoteDiscovery has
          no file-watching hook, so runs are time-based; only runs that see a
          change create a commit.
        '';
        default = "*-*-* 0/1:00:00";
      };

      push = lib.mkEnableOption ''
        Whether to push the snapshots to `remote`.

        Without this the repository stays local, which still gives you history
        but not off-host copies. Set `sshKeyFile` too; the push runs as a user
        with no HOME, so nothing else can supply the key.
      '';

      remote = lib.mkOption {
        type = lib.types.str;
        description = ''
          Git remote pushed to when `push` is set. Anything git accepts works,
          including a local path.

          Keep this free of credentials: for SSH pushes use `sshKeyFile`, and
          for HTTPS use an environment file rather than a URL with a token in
          it, since this value is rendered into the Nix store.
        '';
        default = "";
      };

      author = {
        name = lib.mkOption {
          type = lib.types.str;
          description = "Commit author name recorded on every snapshot.";
          default = "NoteDiscovery";
        };
        email = lib.mkOption {
          type = lib.types.str;
          description = "Commit author email recorded on every snapshot.";
          default = "notediscovery@localhost";
        };
      };

      sshKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        description = ''
          SSH private key used for the push. Any path works, including a SOPS
          secret path, so the key never reaches the Nix store. Leave at `null`
          to fall back to whatever ssh would use by default.
        '';
        default = null;
      };

      sshKnownHostsFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        description = ''
          Known-hosts file for the push. Pinned here because writing one would
          need a writable HOME inside the sandbox. Leave at `null` to use the
          system default, which in this sandbox resolves to nothing.
        '';
        default = null;
      };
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

    systemd.services.${vcsUnit} = lib.mkIf vcs.enable {
      description = "Snapshot the NoteDiscovery vault into git";
      after = [ "systemd-tmpfiles-setup.service" ];
      wants = [ "systemd-tmpfiles-setup.service" ];
      # Left empty on purpose: the timer below owns the schedule, and the unit
      # stays invocable on demand with `systemctl start`.
      wantedBy = [ ];

      serviceConfig = {
        Type = "oneshot";
        ExecStart = snapshotScript;
        StateDirectory = "notediscovery";
        ReadWritePaths = [ notesDir ];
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
        UMask = "0077";
      };
    };

    systemd.timers.${vcsUnit} = lib.mkIf vcs.enable {
      description = "Timer for NoteDiscovery vault snapshots";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = vcs.schedule;
        Unit = "${vcsUnit}.service";
        # A missed run still records whatever changed while the host was down.
        Persistent = true;
      };
    };
  };
}
