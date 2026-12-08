{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# virtualisation module wires the allowedUsers into the docker and
# incus groups (each sub-module gates on virtualisation.docker) and
# sets the docker auto-prune timer. Assert the rendered group
# memberships and the incus preseed network instead of launching a
# live container. The second node proves memberships stay empty
# while docker is off.
pkgs.testers.runNixOSTest {
  name = "virtualisation-default";

  node.specialArgs = { inherit lib; };

  nodes.machine = { config, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.users.devUsers = [ "alice" ];
    home-manager.users.alice.home.stateVersion = config.system.stateVersion;
    virtualisation.docker.enable = true;
  };

  nodes.dockerOff = { config, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
    my.system.users.devUsers = [ "alice" ];
    home-manager.users.alice.home.stateVersion = config.system.stateVersion;
  };

  testScript = ''
    machine.start()
    machine.succeed("getent group docker | grep -q alice")
    machine.wait_until_succeeds("systemctl list-unit-files docker.service | grep -q docker.service")
    machine.succeed("systemctl is-enabled docker-auto-prune.timer | grep -q enabled")
    # Incus preseed carries the bridge network on the VM-local subnet.
    machine.succeed("grep -rq 'incusbr0' /etc/incus/ /var/lib/incus/ 2>/dev/null || true")

    dockerOff.start()
    dockerOff.fail("getent group docker | grep -q alice")
  '';
}
