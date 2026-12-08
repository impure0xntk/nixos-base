{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# worklog module wraps services.wakapi with an sqlite database.
# wakapi needs a real interactive setup before it serves, so assert
# the rendered settings file and unit enablement instead of a live
# heartbeat ingest. The second node proves the module stays inert
# while disabled.
pkgs.testers.runNixOSTest {
  name = "worklog-wakapi";

  node.specialArgs = { inherit lib; };

  nodes.machine = { pkgs, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.worklog = {
      enable = true;
      host = "[IP_ADDRESS]";
      port = 15030;
      # worklog always appends this option to environmentFiles, so
      # it must be a real path even though the salt file already
      # covers the secret. An empty env file keeps evaluation valid.
      environmentFile = "${pkgs.writeText "wakapi-extra-env" ""}";
    };
  };

  nodes.worklogOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files wakapi.service | grep -q wakapi.service")
    machine.succeed("systemctl is-enabled wakapi.service | grep -q enabled")
    machine.succeed("cfg=$(systemctl cat wakapi.service | grep -o '/nix/store/[^ ]*wakapi-settings' | head -1); test -n \"$cfg\" && grep -qF \"listen_ipv4: '[IP_ADDRESS]'\" \"$cfg\"")
    machine.succeed("cfg=$(systemctl cat wakapi.service | grep -o '/nix/store/[^ ]*wakapi-settings' | head -1); grep -q 'port: 15030' \"$cfg\"")
    machine.succeed("cfg=$(systemctl cat wakapi.service | grep -o '/nix/store/[^ ]*wakapi-settings' | head -1); grep -qF 'public_url: http://[IP_ADDRESS]:15030' \"$cfg\"")

    worklogOff.start()
    worklogOff.fail("systemctl is-active --quiet wakapi.service")
    worklogOff.succeed("! systemctl list-unit-files wakapi.service | grep -q wakapi.service")
  '';
}
