{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# The knowledgebase module resolves NoteDiscovery through `pkgs.my.notediscovery`.
# nixos-base does not apply the nix-pkgs overlay itself (the top-level flake
# injects it), so this test wraps the caller's pkgs with a stand-in package
# before handing them to the VM. `pkgs.hello` is enough: the module only ever
# calls lib.getExe on it, exactly like the real Python package.

let
  # The other tests get the overlay through the flake's pkgs; this one needs a
  # `my.notediscovery` attribute that nixos-base cannot know about, so the test
  # supplies it itself. Both pkgs bindings in scope are the same nixpkgs.
  pkgsWithNotediscovery = pkgs.extend (
    final: prev: {
      my = prev.my // {
        notediscovery = prev.hello;
      };
    }
  );
  # Exercises `configFile`: the module never renders its own config, so the
  # path just needs to reach the unit as NOTEDISCOVERY_CONFIG.
  configFile = pkgs.writeText "test-config.yaml" ''
    app:
      name: TestVault
  '';

  # Dummy credentials for this test only. The push target below is a local
  # path, so SSH is never actually invoked; the key and known-hosts files only
  # prove the module renders them into the snapshot script's GIT_SSH_COMMAND.
  secretEnvFile = pkgs.writeText "notediscovery-test-secrets-env" ''
    NOTEDISCOVERY_API_KEY=test-secret-key
  '';
  sshKeyFile = pkgs.writeText "notediscovery-test-deploy-key" ''
    not-a-real-test-key
  '';
  sshKnownHostsFile = pkgs.writeText "notediscovery-test-known-hosts" ''
    vault.example.invalid ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAtest
  '';
in
pkgsWithNotediscovery.testers.runNixOSTest {
  name = "knowledgebase-notediscovery";

  # The modules call lib.my helpers, so the augmented lib from nix-lib must
  # reach the node; same pattern as the other tests in this directory.
  node.specialArgs = { inherit lib; };

  nodes = {
    machine =
      { ... }:
      {
        imports = [ self.nixosModules.${system}.mySystemModules ];

        # Keep the node switchable. Without this core sets
        # system.activatable = false, toplevel ships no `activate`, and the VM
        # panics in initrd-switch-root before any test line runs.
        my.system.core.mutableSystem = true;

        my.system.knowledgebase = {
          enable = true;
          host = "[IP_ADDRESS]";
          port = 11000;
          # Any path works, including one outside the store; the app resolves it
          # through NOTEDISCOVERY_CONFIG instead of the packaged default.
          configFile = configFile;
          environmentFiles = [ secretEnvFile ];
          settings = {
            APP_NAME = "TestVault";
            MCP_ENABLED = "true";
            DEFAULT_THEME = "dark";
            UPLOAD_MAX_IMAGE_MB = "42";
          };
          versionControl = {
            enable = true;
            # Non-default branch, schedule and author so the assertions below
            # prove they reach the timer, the snapshot script and the commits.
            branch = "vault-snapshots";
            schedule = "*-*-* 02:30:00";
            author = {
              name = "TestVault Bot";
              email = "vault@example.invalid";
            };
            # Local bare remote: push is exercised without any network or SSH
            # server, while the ssh options are still rendered into the script.
            push = true;
            remote = "/var/lib/notediscovery/vault.git";
            sshKeyFile = sshKeyFile;
            sshKnownHostsFile = sshKnownHostsFile;
          };
        };
      };

    # Disabled knowledgebase ships no units at all.
    knowledgebaseOff =
      { ... }:
      {
        imports = [ self.nixosModules.${system}.mySystemModules ];
        my.system.core.mutableSystem = true;
      };

    # Knowledgebase without version control serves only the app unit.
    vcsOff =
      { ... }:
      {
        imports = [ self.nixosModules.${system}.mySystemModules ];
        my.system.core.mutableSystem = true;
        my.system.knowledgebase.enable = true;
      };
  };

  testScript = ''
    machine.start()
    # The stand-in package exits immediately, so `wait_for_unit` would race the
    # restart and fail with "inactive and there are no pending jobs". Wait for the
    # unit to appear in the unit list instead; the assertions below read the
    # rendered unit, so the service does not need to stay up.
    machine.succeed("systemctl list-unit-files notediscovery.service | grep -q notediscovery.service")

    # Unit is enabled and carries the module's hardening.
    machine.succeed("systemctl is-enabled notediscovery.service | grep -q enabled")
    machine.succeed("systemctl show notediscovery -p ProtectSystem | grep -q strict")
    machine.succeed("systemctl show notediscovery -p PrivateTmp | grep -q yes")

    # tmpfiles creates both data directories before the namespace is set up,
    # and only those two paths are writable for the app.
    machine.succeed("test -d /var/lib/notediscovery/notes")
    machine.succeed("test -d /var/lib/notediscovery/plugins")
    machine.succeed("stat -c %a /var/lib/notediscovery/notes | grep -qx 700")
    machine.succeed("stat -c %a /var/lib/notediscovery/plugins | grep -qx 700")
    machine.succeed(
        "systemctl show notediscovery -p ReadWritePaths "
        "| grep -qF '/var/lib/notediscovery/notes'"
    )
    machine.succeed(
        "systemctl show notediscovery -p ReadWritePaths "
        "| grep -qF '/var/lib/notediscovery/plugins'"
    )

    # User-supplied environment files come first so they can override the
    # generated settings; the generated file is last and holds the defaults.
    # `systemctl show -p EnvironmentFiles` prints only the first entry, so
    # read the order from the rendered unit text instead.
    unit_text = machine.succeed("systemctl cat notediscovery.service")
    assert (
        unit_text.index("EnvironmentFile=${secretEnvFile}")
        < unit_text.index("notediscovery-env")
    ), unit_text
    env_file = unit_text.split("EnvironmentFile=")[-1].split()[0]
    machine.succeed("grep -q '^NOTEDISCOVERY_API_KEY=test-secret-key$' ${secretEnvFile}")
    machine.succeed(f"grep -qF 'HOST=[IP_ADDRESS]' {env_file}")
    machine.succeed(f"grep -q '^PORT=11000$' {env_file}")
    machine.succeed(f"grep -q '^NOTES_DIR=/var/lib/notediscovery/notes$' {env_file}")
    machine.succeed(f"grep -q '^PLUGINS_DIR=/var/lib/notediscovery/plugins$' {env_file}")
    machine.succeed(f"grep -q '^APP_NAME=TestVault$' {env_file}")
    machine.succeed(f"grep -q '^UPLOAD_MAX_IMAGE_MB=42$' {env_file}")
    machine.succeed(f"grep -q '^MCP_ENABLED=true$' {env_file}")
    machine.succeed(f"grep -q '^DEFAULT_THEME=dark$' {env_file}")

    # configFile reaches the unit as NOTEDISCOVERY_CONFIG so the app resolves
    # that file instead of the one shipped in the package. Interpolated here
    # because the script has its own scope and cannot see Nix bindings.
    machine.succeed(
        "systemctl show notediscovery -p Environment "
        "| grep -qF 'NOTEDISCOVERY_CONFIG=${configFile}'"
    )
    machine.succeed("grep -q TestVault ${configFile}")

    # Version control: the timer drives the unit and nothing else, so the
    # schedule is asserted on the timer and the run is triggered by hand.
    machine.succeed("systemctl is-enabled notediscovery-vcs.timer | grep -q enabled")
    machine.succeed("systemctl show notediscovery-vcs.timer -p Unit | grep -q notediscovery-vcs.service")
    machine.succeed(
        "systemctl cat notediscovery-vcs.timer "
        "| grep -qF 'OnCalendar=*-*-* 02:30:00'"
    )
    machine.succeed(
        "systemctl show notediscovery-vcs -p ProtectSystem | grep -q strict"
    )
    # The vault is the only writable path, as it is for the app itself.
    machine.succeed(
        "systemctl show notediscovery-vcs -p ReadWritePaths "
        "| grep -q '/var/lib/notediscovery/notes'"
    )
    # The push identity is rendered into the snapshot script, not the unit:
    # sshCommand is escaped once for GIT_SSH_COMMAND, so the known-hosts
    # argument appears shell-quoted inside the assignment while `-i` and the
    # key path stay plain. Assert each fragment as it actually renders.
    machine.succeed(
        "script=$(systemctl show notediscovery-vcs -p ExecStart "
        "| grep -o '/nix/store/[^ ;]*notediscovery-vcs-snapshot' | head -1) "
        "&& test -n \"$script\" "
        "&& grep -qF ' -i ' \"$script\" "
        "&& grep -qF 'IdentitiesOnly=yes' \"$script\" "
        "&& grep -qF 'StrictHostKeyChecking=yes' \"$script\" "
        "&& grep -qF 'UserKnownHostsFile=${sshKnownHostsFile}' \"$script\" "
        "&& grep -qF '${sshKeyFile}' \"$script\""
    )

    git_bin = "${lib.getBin pkgs.git}/bin/git"
    notes_dir = "/var/lib/notediscovery/notes"

    # One manual run turns whatever is in the vault into a commit, which is the
    # behaviour the timer repeats on its calendar. Called through its store path
    # because the VM has no git on PATH of its own. The bare remote sits next
    # to the vault so the push lands without any network.
    machine.succeed(f"{git_bin} init -q --bare /var/lib/notediscovery/vault.git")
    machine.succeed(f"echo 'hello' > {notes_dir}/first.md")
    machine.succeed("systemctl start notediscovery-vcs.service")
    machine.succeed(f"{git_bin} -C {notes_dir} log -1 --pretty=%an | grep -qx 'TestVault Bot'")
    machine.succeed(f"{git_bin} -C {notes_dir} log -1 --pretty=%ae | grep -qx vault@example.invalid")
    machine.succeed(f"{git_bin} -C {notes_dir} symbolic-ref --short HEAD | grep -qx vault-snapshots")
    machine.succeed(f"[ -z \"$({git_bin} -C {notes_dir} status --porcelain)\" ]")
    machine.succeed(
        f"{git_bin} --git-dir=/var/lib/notediscovery/vault.git "
        "rev-list --count vault-snapshots | grep -qx 1"
    )

    # A second run with nothing changed must not fail on an empty commit.
    machine.succeed("systemctl start notediscovery-vcs.service")
    machine.succeed(f"{git_bin} -C {notes_dir} rev-list --count HEAD | grep -qx 1")

    # And a change after that lands as the next commit, pushed as well.
    machine.succeed(f"echo 'again' >> {notes_dir}/first.md")
    machine.succeed("systemctl start notediscovery-vcs.service")
    machine.succeed(f"{git_bin} -C {notes_dir} rev-list --count HEAD | grep -qx 2")
    machine.succeed(
        f"{git_bin} --git-dir=/var/lib/notediscovery/vault.git "
        "rev-list --count vault-snapshots | grep -qx 2"
    )

    # Disabled knowledgebase ships neither unit.
    knowledgebaseOff.start()
    knowledgebaseOff.succeed(
        "! systemctl list-unit-files notediscovery.service "
        "| grep -q notediscovery.service"
    )
    knowledgebaseOff.succeed(
        "! systemctl list-unit-files notediscovery-vcs.timer "
        "| grep -q notediscovery-vcs.timer"
    )

    # Knowledgebase without version control still serves, minus the snapshot
    # service and its timer.
    vcsOff.start()
    vcsOff.succeed(
        "systemctl list-unit-files notediscovery.service "
        "| grep -q notediscovery.service"
    )
    vcsOff.succeed(
        "! systemctl list-unit-files notediscovery-vcs.service "
        "| grep -q notediscovery-vcs.service"
    )
    vcsOff.succeed(
        "! systemctl list-unit-files notediscovery-vcs.timer "
        "| grep -q notediscovery-vcs.timer"
    )
  '';
}
