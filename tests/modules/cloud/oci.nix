{ nixpkgs, pkgs, lib, system, self, ... }:

# Oracle Cloud Agent + OCI bastion readiness for NixOS targets.
#
# This VM cannot reach OCI IMDS / the instance-agent API, so the agent itself
# cannot register; the test therefore validates everything the module controls
# without OCI: unit enabled, plugin binaries mirrored to a writable path,
# agent.yml + ExecStart wiring, sshd preconditions, durable user keys.

pkgs.testers.runNixOSTest {
  name = "cloud-oci-agent";

  node.specialArgs = {
    inherit lib;
  };

  nodes.machine = { config, pkgs, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
    my.system.cloud.oci.enable = true;
    my.system.cloud.oci.targetUsers = [ "alice" ];
    my.system.cloud.oci.authorizedKeys.alice = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIReplaceMe bastion-test"
    ];
    users.users.alice = { isNormalUser = true; };
  };

  testScript = ''
    machine.start()

    # Off by default, on via my.system.cloud.oci.enable.
    machine.succeed("test -L /etc/systemd/system/multi-user.target.wants/oracle-cloud-agent.service")

    # Start so preStart mirrors plugin binaries into /var/lib. The agent will
    # fail to register against OCI from this VM and may stop; what matters is
    # that preStart ran and the static configuration is correct.
    machine.succeed("systemctl start oracle-cloud-agent.service || true")

    machine.succeed("test -x /var/lib/oracle-cloud-agent/plugins/bastions/bastions")
    machine.succeed("test -x /var/lib/oracle-cloud-agent/plugins/gomon/gomon")
    machine.succeed("test -f /etc/oracle-cloud-agent/agent.yml")
    machine.succeed("grep -q '/var/lib/oracle-cloud-agent/plugins/bastions/bastions' /etc/oracle-cloud-agent/agent.yml")
    machine.succeed("grep -q -- '-agent-config' /etc/systemd/system/oracle-cloud-agent.service")
    machine.succeed("grep -q 'oracle-cloud-agent/agent' /etc/systemd/system/oracle-cloud-agent.service")
    # bastion plugin injects session keys into %h/.ssh/authorized_keys.
    machine.succeed("sshd -T 2>/dev/null | grep -qi 'authorizedkeysfile'")
    machine.succeed("sshd -T 2>/dev/null | grep -qi '\\.ssh/authorized_keys'")
    machine.succeed("test -d /home/alice")
    # Durable declarative key lands in /etc/ssh/authorized_keys.d/alice.
    machine.succeed("grep -q 'AAAAC3NzaC1lZDI1NTE5AAAAIReplaceMe' /etc/ssh/authorized_keys.d/alice")
  '';
}
