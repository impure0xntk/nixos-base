{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# ai compression module defines the headroom and lean-ctx proxy
# units when compression is enabled. Assert the rendered unit
# enablement and listen ports instead of a live LLM round-trip.
# The second node proves the module stays inert while disabled.
pkgs.testers.runNixOSTest {
  name = "ai-compression";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.ai.proxy = {
      enable = true;
      compression = {
        enable = true;
        headroom = {
          enable = true;
          port = 15087;
        };
        lean-ctx = {
          enable = true;
          port = 15088;
        };
      };
    };
  };

  nodes.compressionOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files headroom-ai.service | grep -q headroom-ai.service")
    machine.succeed("systemctl is-enabled headroom-ai.service | grep -q enabled")
    machine.succeed("systemctl show headroom-ai.service -p ExecStart | grep -q '15087'")
    machine.succeed("systemctl is-enabled lean-ctx.service | grep -q enabled")

    compressionOff.start()
    compressionOff.fail("systemctl is-active --quiet headroom-ai.service")
    compressionOff.succeed("! systemctl is-enabled headroom-ai.service | grep -q enabled")
  '';
}
