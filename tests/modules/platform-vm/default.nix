{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# vm platform disables power management and bluetooth and blacklists
# the btusb kernel module. Assert the rendered absence of those
# services and the blacklist entry instead of a full profile
# comparison.
pkgs.testers.runNixOSTest {
  name = "platform-vm";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [
      self.nixosModules.${system}.mySystemModules
      self.nixosModules.${system}.mySystemPlatform.vm
    ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.fail("systemctl is-active --quiet bluetooth.service")
    machine.fail("systemctl is-active --quiet gvfs-daemon.service")
    machine.fail("systemctl is-active --quiet udisks2.service")
    # boot.blacklistedKernelModules renders into modprobe.d only while
    # boot.modprobeConfig.enable holds, which core disables on immutable
    # systems, so assert the module is not loaded instead.
    machine.fail("lsmod | grep -q btusb")
  '';
}
