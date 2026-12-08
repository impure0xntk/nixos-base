{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# task-management module wraps services.vikunja. The wrapped module
# renders the port and frontend host into /etc/vikunja/config.yaml,
# so assert the unit enablement and that generated file instead of
# a live task round-trip. The second node proves the module stays
# inert while disabled.
pkgs.testers.runNixOSTest {
  name = "task-management-vikunja";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.task-management = {
      enable = true;
      host = "tasks.example.com";
      port = 15056;
    };
  };

  nodes.taskOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files vikunja.service | grep -q vikunja.service")
    machine.succeed("systemctl is-enabled vikunja.service | grep -q enabled")
    machine.succeed("grep -qF 'interface: :15056' /etc/vikunja/config.yaml")
    machine.succeed("grep -qF 'publicurl: http://tasks.example.com/' /etc/vikunja/config.yaml")

    taskOff.start()
    taskOff.fail("systemctl is-active --quiet vikunja.service")
    taskOff.succeed("! systemctl list-unit-files vikunja.service | grep -q vikunja.service")
  '';
}
