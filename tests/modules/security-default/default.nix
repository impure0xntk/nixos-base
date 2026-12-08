{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# security default module replaces sudo with sudo-rs and applies
# kernel hardening. Assert the rendered tools and sysctl values
# instead of exercising a privilege escalation.
pkgs.testers.runNixOSTest {
  name = "security-default";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.succeed("which sudo")
    machine.succeed("sudo -V | grep -q sudo-rs")
    machine.succeed("grep -q 'kernel.kptr_restrict=2' /etc/sysctl.d/60-nixos.conf")
    machine.succeed("test -f /etc/sudoers")
  '';
}
