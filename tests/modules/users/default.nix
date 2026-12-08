{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# users module declares the admin user plus developer users and
# groups, and pins nix trusted/allowed users from them. Assert the
# rendered accounts and nix config instead of logging in. The
# second node proves the defaults stay to the single admin user.
pkgs.testers.runNixOSTest {
  name = "users-default";

  node.specialArgs = { inherit lib; };

  nodes.machine = { config, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.users = {
      adminUser = "nixos";
      adminGroup = "wheel";
      devUsers = [ "alice" ];
      devGroup = "developer";
    };
    # users module creates a home-manager user for each dev user,
    # which requires an explicit stateVersion in the test node.
    home-manager.users.alice.home.stateVersion = config.system.stateVersion;
  };

  nodes.usersDefault = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.succeed("id nixos | grep -q wheel")
    machine.succeed("id alice | grep -q developer")
    machine.succeed("getent group developer | grep -q '^developer:'")
    machine.succeed("grep -q 'trusted-users' /etc/nix/nix.conf && grep -q '@wheel' /etc/nix/nix.conf")
    machine.succeed("grep -q 'allowed-users' /etc/nix/nix.conf && grep -q '@developer' /etc/nix/nix.conf")

    usersDefault.start()
    usersDefault.succeed("id nixos | grep -q wheel")
    usersDefault.fail("id alice")
  '';
}
