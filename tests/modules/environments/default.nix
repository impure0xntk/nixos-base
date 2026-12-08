{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# environments module puts ~/.local/bin on PATH and sets TMPDIR
# unconditionally. Assert the rendered environment files instead
# of a live shell session.
pkgs.testers.runNixOSTest {
  name = "environments-default";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.succeed("grep -r -q TMPDIR /nix/store/*-set-environment")
    machine.succeed("test -f /etc/environment.d/50-systemd-path.conf")
  '';
}
