{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# NixOS-WSL disables boot.initrd, so a wsl node cannot be booted by
# the QEMU test driver (direct boot needs system.build.initialRamdisk).
# Evaluate the platform instead and assert the rendered services: the
# per-user XDG_RUNTIME_DIR fixup units and the socat port forwards.
let
  evaluated = nixpkgs.lib.nixosSystem {
    inherit system;
    specialArgs = {
      # drop the `system` key: nix would read it as the `system` option
      lib = builtins.removeAttrs lib [ "system" ];
      inherit (self) inputs;
    };
    modules = [
      self.nixosModules.${system}.mySystemModules
      self.nixosModules.${system}.mySystemPlatform.wsl
      {
        my.system.core.mutableSystem = true;
        # Plain nixosSystem has no nix-pkgs overlay applied, so modules
        # referencing pkgs.my.* (develop/common) fail. Provide it here.
        nixpkgs.overlays = [ self.inputs.nix-pkgs.overlays.${system} ];
        # The users module forces mutableUsers = false; a plain
        # evaluation has no root password or key to satisfy its
        # lockout assertion (the VM test driver injects one).
        users.allowNoPasswordLogin = lib.mkForce true;
        my.system.users.devUsers = [ "alice" ];
        users.users.alice.isNormalUser = true;
        home-manager.users.alice.home.stateVersion = cfg.system.stateVersion;
        my.system.platform.settings.wsl.portForwarding = [
          {
            local = 18080;
            remote = "127.0.0.1:80";
          }
        ];
      }
    ];
  };
  cfg = evaluated.config;
  fixUnit = cfg.systemd.services."fix-xdg-runtime-dir-alice" or null;
  forwardUnit = cfg.systemd.services."socat-forward-18080" or null;
  assertions = [
    (lib.assertMsg (cfg.my.system.platform.type == "wsl") "wsl: platform type must be wsl")
    (lib.assertMsg (fixUnit != null) "wsl: fix-xdg-runtime-dir-alice.service must exist")
    (lib.assertMsg (
      fixUnit != null && lib.elem "multi-user.target" fixUnit.wantedBy
    ) "wsl: fix-xdg-runtime-dir-alice.service must be wanted by multi-user.target")
    (lib.assertMsg (forwardUnit != null) "wsl: socat-forward-18080.service must exist")
    (lib.assertMsg (
      forwardUnit != null && lib.hasInfix "TCP-LISTEN:18080,fork" forwardUnit.serviceConfig.ExecStart
    ) "wsl: socat unit must listen on the forwarded local port")
    (lib.assertMsg (!cfg.systemd.network.enable) "wsl: systemd-networkd must be disabled")
    (lib.assertMsg (!cfg.security.apparmor.enable) "wsl: apparmor must be disabled")
  ];
in
lib.throwIfNot (lib.all (a: a) assertions) "wsl platform assertions failed" (
  pkgs.runCommand "platform-wsl-config-test" { } ''
    test -n "${cfg.system.build.toplevel}"
    echo "wsl platform config assertions passed" > $out
  ''
)
