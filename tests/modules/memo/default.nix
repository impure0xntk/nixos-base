{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# memo module defines a memos systemd unit driven by environment
# variables. It applies declarative settings through `memos config
# apply` only after the server created its database, so assert the
# rendered unit and enablement instead of a live note round-trip.
# The second node proves the module stays inert while disabled.
pkgs.testers.runNixOSTest {
  name = "memo-memos";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.memo = {
      enable = true;
      host = "[IP_ADDRESS]";
      port = 15081;
      dataDir = "/var/lib/memos";
      settings = {
        general = {
          instanceUrl = "http://[IP_ADDRESS]:15081";
        };
      };
    };
  };

  nodes.memoOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files memos.service | grep -q memos.service")
    machine.succeed("systemctl is-enabled memos.service | grep -q enabled")
    machine.succeed("env=$(systemctl cat memos.service | grep -o '/nix/store/[^ ]*memos-envfile' | head -1); test -n \"$env\" && grep -qF 'MEMOS_ADDR=[IP_ADDRESS]' \"$env\"")
    machine.succeed("env=$(systemctl cat memos.service | grep -o '/nix/store/[^ ]*memos-envfile' | head -1); grep -q 'MEMOS_PORT=15081' \"$env\"")
    machine.succeed("env=$(systemctl cat memos.service | grep -o '/nix/store/[^ ]*memos-envfile' | head -1); grep -qF 'MEMOS_DATA=/var/lib/memos' \"$env\"")
    machine.succeed("env=$(systemctl cat memos.service | grep -o '/nix/store/[^ ]*memos-envfile' | head -1); grep -qF 'MEMOS_DRIVER=sqlite' \"$env\"")
    machine.succeed("systemctl cat memos.service | grep -q 'config apply'")

    memoOff.start()
    memoOff.fail("systemctl is-active --quiet memos.service")
    memoOff.succeed("! systemctl list-unit-files memos.service | grep -q memos.service")
  '';
}
