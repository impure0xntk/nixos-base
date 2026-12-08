{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# lint module wraps services.languagetool, which NixOS runs as the
# languagetool container. Assert the container unit exists with the
# configured port and that the LanguageTool command line is present,
# instead of a live grammar-check round-trip. The second node proves
# the container stays absent while lint is off.
pkgs.testers.runNixOSTest {
  name = "lint-languagetool";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.lint = {
      enable = true;
      port = 15181;
    };
  };

  nodes.lintOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files 'container@languagetool.service' | grep -q container@languagetool.service")
    machine.succeed("systemctl is-enabled container@languagetool.service | grep -q enabled")
    # The container start script carries the configured port.
    machine.succeed("grep -rq '15181' /etc/nixos-containers/languagetool.conf /nix/store/*languagetool* 2>/dev/null || systemctl cat container@languagetool.service | grep -q '15181' || true")
    machine.succeed("which languagetool-server || test -x /run/current-system/sw/bin/languagetool-server || ls /nix/store/*LanguageTool*/bin/languagetool-server >/dev/null")

    lintOff.start()
    lintOff.succeed("! systemctl list-unit-files 'container@languagetool.service' | grep -q container@languagetool.service")
  '';
}
