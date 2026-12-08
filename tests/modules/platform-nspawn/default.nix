{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# nspawn platform marks the system as an nspawn container, disables
# nftables and installs /sbin/init pointing at the current system.
# A full nspawn boot cannot run inside the test VM, so evaluate the
# platform and assert the rendered configuration values instead.
let
  evaluated = nixpkgs.lib.nixosSystem {
    inherit system;
    specialArgs = {
      lib = builtins.removeAttrs lib [ "system" ];
      inherit (self) inputs;
    };
    modules = [
      self.nixosModules.${system}.mySystemModules
      self.nixosModules.${system}.mySystemPlatform.nspawn
      {
        my.system.core.mutableSystem = true;
        # The users module forces mutableUsers = false; a plain
        # evaluation has no root password or key to satisfy its
        # lockout assertion (the VM test driver injects one).
        users.allowNoPasswordLogin = lib.mkForce true;
      }
    ];
  };
  cfg = evaluated.config;
  assertions = [
    (lib.assertMsg cfg.boot.isNspawnContainer "nspawn: boot.isNspawnContainer must be true")
    (lib.assertMsg (!cfg.networking.nftables.enable) "nspawn: nftables must be disabled")
    (lib.assertMsg (cfg.my.system.platform.type == "nspawn") "nspawn: platform type must be nspawn")
  ];
in
lib.throwIfNot (lib.all (a: a) assertions) "nspawn platform assertions failed" (
  pkgs.runCommand "platform-nspawn-config-test" { } ''
    test -n "${cfg.system.build.toplevel}"
    echo "nspawn platform config assertions passed" > $out
  ''
)
