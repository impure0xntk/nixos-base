{ nixpkgs, pkgs, lib, system, self, ... }:

# Oracle Cloud Agent + OCI bastion readiness for NixOS targets.
#
# This VM cannot reach OCI IMDS / the instance-agent API, so the agent itself
# cannot register; the test therefore validates everything the module controls
# without OCI: unit enabled, plugin binaries mirrored to a writable path,
# agent.yml + ExecStart wiring, sshd preconditions, durable user keys.
#
# `agentOnly` is the negative case: with bastion disabled the agent must run
# without any sshd hardening, bastions plugin or authorized_keys.d entry.

pkgs.testers.runNixOSTest {
  name = "cloud-oci-agent";

  node.specialArgs = {
    inherit lib;
  };

  nodes.machine = { config, pkgs, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
    my.system.cloud.oci.bastion = {
      enable = true;
      targetUsers = [ "alice" ];
      authorizedKeys.alice = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIReplaceMe bastion-test"
      ];
    };
    # Low-footprint knobs: poll less often, cap the unit.
    my.system.cloud.oci = {
      healthCheckInterval = "30m";
      pluginConfig.gomon.telemetryInterval = "60s";
      cpuQuota = "20%";
      nice = 10;
      restartSec = 120;
    };
    users.users.alice = { isNormalUser = true; };
  };

  nodes.agentOnly = { config, pkgs, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
    my.system.cloud.oci = {
      enable = true;
      plugins = [ "gomon" ];
    };
  };

  testScript = ''
    machine.start()

    # bastion.enable implies the agent, so the unit is wanted by default.
    machine.succeed("test -L /etc/systemd/system/multi-user.target.wants/oracle-cloud-agent.service")

    # Start so preStart mirrors plugin binaries into /var/lib. The agent will
    # fail to register against OCI from this VM and may stop; all that matters
    # is that preStart ran and static configuration is correct.
    machine.succeed("systemctl start oracle-cloud-agent.service || true")

    machine.succeed("test -x /var/lib/oracle-cloud-agent/plugins/bastions/bastions")
    # go-plugin handshake socket dir: absent => every plugin fails to boot.
    machine.succeed("test -d /var/lib/oracle-cloud-agent/tmp")
    machine.succeed("test -f /etc/oracle-cloud-agent/agent.yml")
    machine.succeed("grep -q '/var/lib/oracle-cloud-agent/plugins/bastions/bastions' /etc/oracle-cloud-agent/agent.yml")
    machine.succeed("grep -q -- '-agent-config' /etc/systemd/system/oracle-cloud-agent.service")
    machine.succeed("grep -q 'oracle-cloud-agent/agent' /etc/systemd/system/oracle-cloud-agent.service")
    # Bastion validator expects a single AuthorizedKeysFile target, so the
    # homedir file is off and only the authorized_keys.d entry remains.
    machine.succeed("sshd -T 2>/dev/null | grep -qi 'authorizedkeysfile'")
    machine.succeed("sshd -T 2>/dev/null | grep -qi 'authorized_keys\\.d/%u'")
    machine.succeed("test -d /home/alice")
    # tmpfiles creates ~/.ssh so the plugin has somewhere to inject keys.
    machine.succeed("test -d /home/alice/.ssh")
    # Durable declarative key lands in /etc/ssh/authorized_keys.d/alice.
    machine.succeed("grep -q 'AAAAC3NzaC1lZDI1NTE5AAAAIReplaceMe' /etc/ssh/authorized_keys.d/alice")

    # Slowed cadences reach agent.yml and the layered plugin config.
    machine.succeed("grep -q '^pluginHealthCheckInterval: \"30m\"' /etc/oracle-cloud-agent/agent.yml")
    machine.succeed("grep -q '^telemetryInterval: 60s' /etc/oracle-cloud-agent/plugins/gomon/config.yml")
    # Comments and untouched keys survive the rewrite.
    machine.succeed("grep -q 'metrics batch' /etc/oracle-cloud-agent/plugins/gomon/config.yml")
    machine.succeed("grep -q '^telemetryBatchSize: 6' /etc/oracle-cloud-agent/plugins/gomon/config.yml")
    machine.succeed("grep -q '^Nice=' /etc/systemd/system/oracle-cloud-agent.service")
    machine.succeed("grep -q 'RestartSec=120' /etc/systemd/system/oracle-cloud-agent.service")

    agentOnly.start()
    agentOnly.succeed("systemctl start oracle-cloud-agent.service || true")
    agentOnly.succeed("test -x /var/lib/oracle-cloud-agent/plugins/gomon/gomon")
    agentOnly.succeed("test -d /var/lib/oracle-cloud-agent/tmp")
    # Nothing bastion-specific may leak into an agent-only install.
    agentOnly.fail("grep -q 'bastions' /etc/oracle-cloud-agent/agent.yml")
    agentOnly.fail("test -e /var/lib/oracle-cloud-agent/plugins/bastions/bastions")
    agentOnly.fail("systemctl is-enabled sshd.service")
  '';
}
