{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# The content-moderation module registers a custom LiteLLM guardrail, so the
# test has two things to prove: the guardrail reaches the rendered LiteLLM
# config with the sandbox-friendly parameters, and the interpreter that runs
# LiteLLM can actually import it (LiteLLM resolves custom guardrails by import,
# not by PATH).
#
# `pkgs.my.litellm-guardrail-secret-mask` lives in nix-pkgs, which nixos-base
# does not apply itself, so this test extends pkgs with a stand-in package.

let
  # Stand-in for the guardrail. python3.withPackages filters its inputs on the
  # `pythonModule` passthru, so a bare derivation would be dropped from the env
  # with no error; the real package gets the flag from buildPythonPackage.
  guardrailStub =
    (pkgs.runCommand "litellm-guardrail-secret-mask-stub" { } ''
      mkdir -p $out/${pkgs.python3.sitePackages}/litellm_guardrail_secret_mask
      echo '__version__ = "0.0.0"' \
        > $out/${pkgs.python3.sitePackages}/litellm_guardrail_secret_mask/__init__.py
      mkdir -p $out/share/litellm-guardrail-secret-mask
      printf 'title = "bundled-stub"\n' \
        > $out/share/litellm-guardrail-secret-mask/betterleaks.toml
    '').overrideAttrs
      (old: {
        # python3.withPackages filters on this flag, so without it the env silently
        # drops the guardrail and the import below would fail. The real package gets
        # it from buildPythonPackage.
        passthru = (old.passthru or { }) // {
          pythonModule = pkgs.python3;
        };
      });

  pkgsWithGuardrail = pkgs.extend (
    final: prev: {
      my = prev.my // {
        litellm-guardrail-secret-mask = guardrailStub;
      };
    }
  );

  # Non-default so the assertions cannot pass on the module's own defaults.
  auditLogPath = "/var/lib/litellm/moderation-audit.jsonl";
  auditLogDir = dirOf auditLogPath;
  betterleaksBin = lib.getExe pkgs.unstable.betterleaks;
  # Only the title and a rule id are asserted, so the rendered TOML gets checked
  # by betterleaks itself instead of by grepping a store path nothing else reaches.
  betterleaksConfig = {
    title = "litellm-secret-mask-custom";
    allowlist.regexes = [ ''^\$\{[A-Z_]+\}$'' ];
    rules = [
      {
        id = "internal-token";
        regex = "internal-[A-Za-z0-9]{20,}";
        keywords = [ "internal-" ];
      }
    ];
  };
  # The interpreter the module wires up, so the assertion can pin the exact
  # site-packages path it has to export as PYTHONPATH.
  pythonEnv = (pkgs.unstable.python3.withPackages (py: [ guardrailStub ])).overrideAttrs (_: {
    ignoreCollisions = true;
  });
  pythonSite = "${pythonEnv}/${pythonEnv.sitePackages}";
  # Called by store path: the VM has no python3 of its own on PATH.
  pythonBin = "${pythonEnv}/bin/python3";
in
pkgsWithGuardrail.testers.runNixOSTest {
  name = "ai-content-moderation";

  # The modules call lib.my helpers, so the augmented lib from nix-lib must
  # reach the node; same pattern as the other tests in this directory.
  node.specialArgs = { inherit lib; };

  nodes.machine =
    { ... }:
    {
      imports = [ self.nixosModules.${system}.mySystemModules ];

      # Keep the node switchable. Without this core sets
      # system.activatable = false, toplevel ships no `activate`, and the VM
      # panics in initrd-switch-root before any test line runs.
      my.system.core.mutableSystem = true;

      my.system.ai = {
        enable = true;
        proxy = {
          enable = true;
          contentModeration = {
            enable = true;
            inherit auditLogPath;
          };
        };
      };
    };

  # betterleaksConfig left null: the package's bundled config must win, so no
  # betterleaks_config key may reach the render at all.
  nodes.betterleaksDefault =
    { ... }:
    {
      imports = [ self.nixosModules.${system}.mySystemModules ];
      my.system.core.mutableSystem = true;
      my.system.ai = {
        enable = true;
        proxy = {
          enable = true;
          contentModeration = {
            enable = true;
            inherit auditLogPath;
          };
        };
      };
    };

  # Custom betterleaksConfig on a separate node: the default has to be observed
  # too, and betterleaksConfig is fixed at eval time.
  nodes.betterleaksCustom =
    { ... }:
    {
      imports = [ self.nixosModules.${system}.mySystemModules ];
      my.system.core.mutableSystem = true;
      my.system.ai = {
        enable = true;
        proxy = {
          enable = true;
          contentModeration = {
            enable = true;
            inherit auditLogPath betterleaksConfig;
          };
        };
      };
    };

  # Negative case: same node config minus the guardrail. Nothing moderation
  # related may leak into the LiteLLM unit or its config.
  nodes.moderationOff =
    { ... }:
    {
      imports = [ self.nixosModules.${system}.mySystemModules ];
      my.system.core.mutableSystem = true;
      my.system.ai = {
        enable = true;
        proxy.enable = true;
      };
    };

  testScript = ''
    machine.start()

    # LiteLLM rewrites its packaged UI on startup and needs the tiktoken cache
    # seeded, but the service does not have to stay up: every assertion below
    # reads the rendered unit and config. Wait for the unit to exist instead of
    # for it to become active, which would race the restart loop.
    machine.succeed("systemctl list-unit-files litellm.service | grep -q litellm.service")
    machine.succeed("systemctl is-enabled litellm.service | grep -q enabled")

    # The guardrail entry reaches the generated LiteLLM config, which is the
    # last --config argument of the unit.
    machine.succeed(
        "config=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& test -n \"$config\" "
        "&& grep -q 'guardrail_name: content-moderation' \"$config\""
    )
    machine.succeed(
        "config=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& grep -q 'guardrail: litellm_guardrail_secret_mask.SecretMaskGuardrail' \"$config\""
    )
    # Both hooks: post_call is the only one that sees a streaming chunk.
    machine.succeed(
        "config=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& grep -q -e '- pre_call' -e '- post_call' \"$config\""
    )
    machine.succeed(
        "config=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& grep -q 'default_on: true' \"$config\" "
        "&& grep -q 'on_detection: mask' \"$config\" "
        # irreversible flattens a lone finding to the literal "REDACTED", so the
        # module has to pin reversible to keep substring masking.
        "&& grep -q 'token_mode: reversible' \"$config\" "
        "&& grep -q 'scan_scope: both' \"$config\""
    )
    # The configured path, not the module default, has to reach the guardrail.
    machine.succeed(
        "config=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& grep -qF 'audit_log_path: ${auditLogPath}' \"$config\" "
        "&& grep -qF 'betterleaks_binary: ${betterleaksBin}' \"$config\""
    )

    # LiteLLM imports custom guardrails, so the interpreter that runs the service
    # has to see the package. The expected site-packages directory is computed
    # here rather than read back from the unit, which would only assert that the
    # module agrees with itself.
    machine.succeed(
        "systemctl show litellm -p Environment "
        "| grep -qF 'PYTHONPATH=${pythonSite}'"
    )
    # And the package really is importable from that path, which is the
    # resolution mechanism LiteLLM uses for a custom guardrail.
    machine.succeed(
        "PYTHONPATH=${pythonSite} ${pythonBin} -c 'import litellm_guardrail_secret_mask'"
    )

    # ProtectSystem=strict from compression.nix keeps everything read-only, so
    # the audit directory needs both the write exemption and to exist.
    machine.succeed("systemctl show litellm -p ProtectSystem | grep -q strict")
    machine.succeed(
        "systemctl show litellm -p ReadWritePaths "
        "| grep -q '${auditLogDir}'"
    )
    machine.succeed("test -d ${auditLogDir}")

    moderationOff.start()
    moderationOff.succeed("systemctl list-unit-files litellm.service | grep -q litellm.service")
    moderationOff.fail(
        "config=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& grep -q 'content-moderation' \"$config\""
    )
    moderationOff.fail(
        "systemctl show litellm -p Environment | grep -qF 'PYTHONPATH='"
    )

    betterleaksDefault.start()
    betterleaksDefault.succeed(
        "systemctl list-unit-files litellm.service | grep -q litellm.service"
    )
    betterleaksDefault.succeed(
        "config=$(systemctl show litellm -p ExecStart "
        "| grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& test -n \"$config\" " +
        "&& grep -q 'betterleaks_binary: ${betterleaksBin}' \"$config\" " +
        "&& ! grep -q 'betterleaks_config' \"$config\""
    )

    betterleaksCustom.start()
    betterleaksCustom.succeed(
        "systemctl list-unit-files litellm.service | grep -q litellm.service"
    )
    betterleaksCustom.succeed(
        "config=$(systemctl show litellm -p ExecStart "
        "| grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& test -n \"$config\" " +
        "&& cfg=$(grep 'betterleaks_config:' \"$config\" | sed 's/.*betterleaks_config: //') " +
        "&& test -n \"$cfg\" " +
        "&& grep -q 'title = \"litellm-secret-mask-custom\"' \"$cfg\" " +
        "&& grep -q 'id = \"internal-token\"' \"$cfg\""
    )
    # betterleaks parses the file, so this catches a render that only looks
    # right: broken TOML or an unparseable rule fails here, not on the first
    # request. It scans stdin the way the guardrail invokes it.
    betterleaksCustom.succeed(
        "config=$(systemctl show litellm -p ExecStart "
        "| grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& cfg=$(grep 'betterleaks_config:' \"$config\" | sed 's/.*betterleaks_config: //') " +
        "&& echo 'internal-abcdefghijklmnopqrstuvwxyz' " +
        "| ${betterleaksBin} stdin --config \"$cfg\" " +
        "--report-format json --report-path - --no-banner --exit-code 0 " +
        "| grep -q 'internal-token'"
    )
  '';
}
