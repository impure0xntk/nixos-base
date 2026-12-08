{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# security STIG module hardens auditd, pam faillock, login notice
# and kernel parameters. Assert the rendered service state and
# config files instead of exercising failed logins.
pkgs.testers.runNixOSTest {
  name = "security-stig";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files auditd.service | grep -q auditd.service")
    machine.succeed("systemctl is-enabled auditd.service | grep -q enabled")
    machine.succeed("systemctl is-active --quiet auditd.service")
    machine.succeed("grep -q 'pam_faillock' /etc/pam.d/login")
    machine.succeed("grep -q 'pwquality' /etc/pam.d/login")
    machine.succeed("grep -q 'secured information system' /etc/issue")
    machine.succeed("grep -q 'ENCRYPT_METHOD SHA256' /etc/login.defs")
    machine.succeed("grep -q 'kernel.kptr_restrict=2' /etc/sysctl.d/60-nixos.conf")
  '';
}
