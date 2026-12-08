{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# develop common installs the shared editor, shell and ssh setup
# when a dev user exists. Assert the rendered tools and the ssh
# service instead of a live remote development session. The
# second node has no dev user, which leaves the setup inert.
pkgs.testers.runNixOSTest {
  name = "develop-common";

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
  };

  nodes.noDev = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.succeed("which git")
    machine.succeed("which ssh")
    machine.wait_until_succeeds("systemctl is-active --quiet sshd.service")

    noDev.start()
    noDev.fail("which git")
  '';
}
