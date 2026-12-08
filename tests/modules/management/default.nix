{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# management agent module opens the agent ssh port with key-only
# auth and wires the named user pubkeys, plus fail2ban. Assert the
# rendered sshd config, the authorized keys and fail2ban enablement
# instead of a live ssh login. The second node proves the module
# stays inert while disabled.
pkgs.testers.runNixOSTest {
  name = "management-agent";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.management.agent = {
      enable = true;
      ssh = {
        port = 20022;
        user = "nixos";
        pubKeys = [
          "ssh-ed25519 AAAAtestkey test@example.com"
        ];
      };
    };
  };

  nodes.managementOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files sshd.service | grep -q sshd.service")
    machine.succeed("grep -q '^Port 20022' /etc/ssh/sshd_config")
    machine.succeed("grep -q '^AllowUsers nixos' /etc/ssh/sshd_config")
    machine.succeed("grep -q '^PasswordAuthentication no' /etc/ssh/sshd_config")
    machine.succeed("grep -qh 'AAAtestkey' /home/nixos/.ssh/authorized_keys /etc/ssh/authorized_keys.d/* 2>/dev/null")
    machine.succeed("systemctl is-enabled fail2ban.service | grep -q enabled")

    managementOff.start()
    managementOff.fail("systemctl is-active --quiet fail2ban.service")
    managementOff.fail("grep -q '^Port 20022' /etc/ssh/sshd_config")
  '';
}
