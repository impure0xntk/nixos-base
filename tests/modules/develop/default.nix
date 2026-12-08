{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# develop.nix module switches the node to the Lix package and
# enables flakes plus nix-index-database. Assert the rendered nix
# config and the index database tools instead of a live build.
# The second node proves the gates stay off while disabled, but
# still carries a dev user for the assertion prerequisite.
pkgs.testers.runNixOSTest {
  name = "develop-nix";

  node.specialArgs = { inherit lib; };

  nodes.machine = { config, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.users = {
      devUsers = [ "alice" ];
    };
    home-manager.users.alice.home.stateVersion = config.system.stateVersion;
    my.system.develop.nix.enable = true;
  };

  nodes.developOff = { config, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
    my.system.users = {
      devUsers = [ "alice" ];
    };
    home-manager.users.alice.home.stateVersion = config.system.stateVersion;
  };

  testScript = ''
    machine.start()
    machine.succeed("grep -q 'experimental-features' /etc/nix/nix.conf && grep -q 'flakes' /etc/nix/nix.conf")
    machine.succeed("which nix-index")
    machine.succeed("which comma")

    developOff.start()
    developOff.fail("which comma")
  '';
}
