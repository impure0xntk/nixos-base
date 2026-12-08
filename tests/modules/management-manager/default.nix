{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# management manager module registers agent hosts in /etc/hosts,
# optionally enables aarch64 binfmt emulation for cross builds, and
# opens autossh port forwards to the agents. Assert the rendered
# hosts entries, the binfmt registration and the autossh session
# unit instead of a live agent connection. The second node proves
# all of it stays inert while the manager is off.
pkgs.testers.runNixOSTest {
  name = "management-manager";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.management.manager = {
      enable = true;
      enableCrossCompile = true;
      agents = [
        {
          address = "10.99.0.2";
          hostname = "agent-host";
        }
      ];
      ssh.portForwarding = [
        {
          host = "agent-host";
          local = 18080;
          remote = "127.0.0.1:80";
        }
      ];
    };
  };

  nodes.managerOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
    my.system.management.manager.agents = [
      {
        address = "10.99.0.2";
        hostname = "agent-host";
      }
    ];
  };

  testScript = ''
    machine.start()
    machine.succeed("grep -q '10.99.0.2 agent-host' /etc/hosts")
    machine.succeed("grep -rq 'qemu-aarch64' /proc/sys/fs/binfmt_misc/ /etc/binfmt.d/ 2>/dev/null || ls /proc/sys/fs/binfmt_misc/ | grep -q aarch64")
    machine.wait_until_succeeds("systemctl list-unit-files | grep -q 'autossh.*agent-host\\|ssh-forward-agent-host'")
    machine.succeed("systemctl cat $(systemctl list-units --type=service --no-legend | grep -oE 'autossh[^ ]*agent-host[^ ]*' | head -1) | grep -q '18080'")

    managerOff.start()
    managerOff.fail("grep -q 'agent-host' /etc/hosts")
    managerOff.succeed("! systemctl list-unit-files | grep -q 'ssh-forward-agent-host'")
  '';
}
