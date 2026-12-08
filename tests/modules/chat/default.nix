{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# chat module wraps services.matrix-tuwunel. The module maps host,
# port and server_name into the generated tuwunel.toml. Assert the
# rendered config file and unit enablement instead of a live
# federation handshake. The second node proves the module stays
# inert while disabled.
pkgs.testers.runNixOSTest {
  name = "chat-tuwunel";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.chat = {
      enable = true;
      serverName = "matrix.example.com";
      host = "[IP_ADDRESS]";
      port = 16167;
    };
  };

  nodes.chatOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files tuwunel.service | grep -q tuwunel.service")
    machine.succeed("systemctl is-enabled tuwunel.service | grep -q enabled")
    machine.succeed("cfg=$(systemctl show tuwunel -p Environment | grep -o '/nix/store/[^ ]*tuwunel.toml' | head -1) && test -n \"$cfg\" && grep -qF 'server_name = \"matrix.example.com\"' \"$cfg\"")
    machine.succeed("cfg=$(systemctl show tuwunel -p Environment | grep -o '/nix/store/[^ ]*tuwunel.toml' | head -1) && grep -q '16167' \"$cfg\"")

    chatOff.start()
    chatOff.fail("systemctl is-active --quiet tuwunel.service")
    chatOff.succeed("! systemctl list-unit-files tuwunel.service | grep -q tuwunel.service")
  '';
}
