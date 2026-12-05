# OCI Bastion readiness on top of the Oracle Cloud Agent.
#
# Managed SSH sessions need more than a running agent: sshd must accept pubkey
# logins into a per-user, agent-writable authorized_keys, and target users must
# already have a ~/.ssh to inject session keys into. None of that is relevant
# when the agent runs for other plugins, so every bastion-only knob lives here
# and is inert unless my.system.cloud.oci.bastion.enable is true.
#
# The OCI-side half (enabling the Bastion plugin on the instance) is a control
# plane action this module cannot perform; see ../../../docs/oci-bastion-nixos.md.

{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.my.system.cloud.oci;
  bastionCfg = cfg.bastion;

  # Users may be declared after this module is evaluated, so only touch the
  # ones that exist; `targetUsers` assertion below reports the missing ones.
  declaredTargets = builtins.filter (u: builtins.hasAttr u config.users.users) bastionCfg.targetUsers;

  # The plugin appends to ~/.ssh/authorized_keys and does not create ~/.ssh
  # itself; without it, session-key injection fails on a fresh user. Only the
  # directory: the file may be a symlink managed elsewhere (home-manager).
  # Users without a real home (/var/empty) cannot receive session keys anyway.
  injectableTargets = builtins.filter (
    u: config.users.users.${u}.home != "/var/empty"
  ) declaredTargets;

  oracleCloudAgentOsRelease = pkgs.writeText "oracle-cloud-agent-os-release" ''
    NAME="Oracle Linux Server"
    VERSION="9.6"
    ID="ol"
    ID_LIKE="fedora"
    VARIANT="Server"
    VARIANT_ID="server"
    VERSION_ID="9.6"
    PLATFORM_ID="platform:el9"
    PRETTY_NAME="Oracle Linux Server 9.6"
    ANSI_COLOR="0;31"
    CPE_NAME="cpe:/o:oracle:linux:9:6:server"
    HOME_URL="https://linux.oracle.com/"
    BUG_REPORT_URL="https://bugzilla.oracle.com/"
    ORACLE_BUGZILLA_PRODUCT="Oracle Linux 9"
    ORACLE_BUGZILLA_PRODUCT_VERSION=9.6
    ORACLE_SUPPORT_PRODUCT="Oracle Linux"
    ORACLE_SUPPORT_PRODUCT_VERSION="9.6"
  '';
in
{
  options.my.system.cloud.oci.bastion = {
    enable = lib.mkEnableOption ''
      Let OCI Bastion managed SSH sessions reach this instance. Implies
      my.system.cloud.oci.enable (the agent), forces the `bastions` plugin into
      my.system.cloud.oci.plugins, and hardens sshd for session-key injection.
      Still requires the Bastion plugin enabled OCI-side
      (`oci compute instance update --agent-config ...`).
    '';
    ports = lib.mkOption {
      type = lib.types.listOf lib.types.int;
      default = [ ];
      example = [ 22 ];
      description = "Port for bastion SSH access.";
    };
    targetUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "alice" ];
      description = ''
        Linux users OCI Bastion sessions may log in as. Each must exist in
        config.users.users; their home is where the bastion plugin injects
        per-session keys (so services.openssh.authorizedKeysInHomedir stays
        true while this is enabled).
      '';
    };
    authorizedKeys = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = { };
      example = {
        alice = [ "ssh-ed25519 AAAAC3... bastion-client" ];
      };
      description = ''
        Durable bastion client public keys, keyed by target user. They land in
        /etc/ssh/authorized_keys.d/<user> and survive nixos-rebuild, unlike
        agent-injected session keys which expire at TTL. These keys also make
        port-forwarding sessions work without the agent at all.
      '';
    };
  };

  config = lib.mkIf bastionCfg.enable {
    # Bastion cannot work without the agent; enabling it opts into the agent
    # unless the machine explicitly turned my.system.cloud.oci.enable off.
    my.system.cloud.oci.enable = lib.mkDefault true;

    assertions = [
      {
        assertion = cfg.enable;
        message = "my.system.cloud.oci.bastion.enable requires my.system.cloud.oci.enable: the bastions plugin only runs under the Oracle Cloud Agent.";
      }
      {
        assertion = lib.all (u: builtins.hasAttr u config.users.users) bastionCfg.targetUsers;
        message = ''
          my.system.cloud.oci.bastion.targetUsers references users missing from
          config.users.users: ${lib.concatStringsSep ", " bastionCfg.targetUsers}.
        '';
      }
    ];

    # sshd must accept pubkey logins with per-user writable authorized_keys so
    # the bastion plugin can inject session keys at runtime. mkDefault rather
    # than force, so a machine that disables this trips the assertion above
    # instead of silently losing bastion access.
    services.openssh = {
      enable = lib.mkDefault true;
      ports = bastionCfg.ports;
      openFirewall = lib.mkDefault true;

      # By default, sshd watches 2 targets: [ "%h/.ssh/authorized_keys" "/etc/ssh/authorized_keys.d/%u"];
      # Bastion validator expects only 1 target
      authorizedKeysInHomedir = false;

      settings = {
        PasswordAuthentication = lib.mkDefault false;
        KbdInteractiveAuthentication = lib.mkDefault false;
        PubkeyAuthentication = lib.mkDefault true;

        # Must use old crypto algorithms for Managed SSH.
        # https://medium.com/@liana.lixandru/using-oracle-cloud-infrastructure-bastion-with-openssh-8-8-or-greater-45cdb33ad61a
        #
        # These algorithms have a lower priority than standard ones.
        KexAlgorithms = lib.mkOrder 2000 [
          "curve25519-sha256"
          "curve25519-sha256@libssh.org"
          "ecdh-sha2-nistp256"
        ];
        Ciphers = lib.mkOrder 2000 [
          "aes256-ctr"
          "aes192-ctr"
          "aes128-ctr"
        ];
        Macs = lib.mkOrder 2000 [
          "hmac-sha2-512"
          "hmac-sha2-256"
        ];
      };
    };

    # Durable bastion client keys per user: /etc/ssh/authorized_keys.d/<user>.
    users.users = lib.mapAttrs (_u: keys: {
      isNormalUser = lib.mkDefault true;
      openssh.authorizedKeys.keys = keys;
    }) bastionCfg.authorizedKeys;

    # The plugin appends to ~/.ssh/authorized_keys and does not create ~/.ssh
    # itself; without it, session-key injection fails on a fresh user. Only the
    # directory: the file may be a symlink managed elsewhere (home-manager).
    systemd.tmpfiles.rules = map (
      u:
      let
        uu = config.users.users.${u};
      in
      "d ${uu.home}/.ssh 0700 ${u} ${uu.group} - -"
    ) injectableTargets;

    # Bastion SSHD validation workaround
    systemd.services.oracle-cloud-agent.serviceConfig.BindReadOnlyPaths = [
      "${oracleCloudAgentOsRelease}:/etc/os-release"
    ];
  };
}
