{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# locales module has no enable gate: it unconditionally pins Tokyo
# timezone, C.UTF-8 default locale, jp106 console keymap, and the
# ja_JP/en_US supported locales. Assert each rendered value on a
# node that imports the full module set.
pkgs.testers.runNixOSTest {
  name = "locales-default";
  node.specialArgs = { inherit lib; };
  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
  };
  testScript = ''
    machine.start()
    machine.succeed("timedatectl show -p Timezone --value | grep -qx Asia/Tokyo")
    machine.succeed("readlink /etc/localtime | grep -q 'zoneinfo/Asia/Tokyo'")
    machine.succeed("grep -qx 'LANG=C.UTF-8' /etc/locale.conf")
    machine.succeed("locale -a | grep -qi ja_JP")
    machine.succeed("locale -a | grep -qi en_US")
    machine.succeed("grep -q '^KEYMAP=jp106' /etc/vconsole.conf")
  '';
}
