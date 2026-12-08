{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# workflow module wraps services.n8n. The wrapped module renders
# the host, port and webhook URL into the unit environment, so
# assert the unit enablement and those variables instead of a live
# workflow round-trip. The second node proves the module stays
# inert while disabled.
pkgs.testers.runNixOSTest {
  name = "workflow-n8n";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.workflow = {
      enable = true;
      host = "workflow.example.com";
      port = 15067;
    };
  };

  nodes.workflowOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files n8n.service | grep -q n8n.service")
    machine.succeed("systemctl is-enabled n8n.service | grep -q enabled")
    machine.succeed("systemctl show n8n.service -p Environment | grep -q 'N8N_HOST=workflow.example.com'")
    machine.succeed("systemctl show n8n.service -p Environment | grep -q 'N8N_PORT=15067'")

    workflowOff.start()
    workflowOff.fail("systemctl is-active --quiet n8n.service")
    workflowOff.succeed("! systemctl list-unit-files n8n.service | grep -q n8n.service")
  '';
}
