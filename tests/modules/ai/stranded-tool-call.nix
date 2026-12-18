{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# The stranded-tool-call module registers a custom LiteLLM guardrail, so the
# test proves the guardrail reaches the rendered config, every deployment gets
# its name in litellm_params.guardrails, and the interpreter that runs LiteLLM
# can import the package. `pkgs.my.litellm-guardrail-stranded-tool-call` lives
# in nix-pkgs, which nixos-base does not apply itself, so this test extends
# pkgs with a stand-in package.

let
  guardrailStub =
    (pkgs.runCommand "litellm-guardrail-stranded-tool-call-stub" { } ''
      mkdir -p $out/${pkgs.unstable.python3.sitePackages}/callbacks
      cat > $out/${pkgs.unstable.python3.sitePackages}/callbacks/stranded_tool_calls.py <<'EOF'
      class StrandedToolCallsCallback:
          pass
      EOF
    '').overrideAttrs
      (old: {
        passthru = (old.passthru or { }) // {
          pythonModule = pkgs.unstable.python3;
        };
      });

  pkgsWithGuardrail = pkgs.extend (
    final: prev: {
      my = prev.my // {
        litellm-guardrail-stranded-tool-call = guardrailStub;
      };
    }
  );

  # The interpreter the module wires up, so the assertion can pin the exact
  # site-packages path it has to export as PYTHONPATH.
  pythonEnv = (pkgs.unstable.python3.withPackages (py: [ guardrailStub ])).overrideAttrs (_: {
    ignoreCollisions = true;
  });
  pythonSite = "${pythonEnv}/${pythonEnv.sitePackages}";
  pythonBin = "${pythonEnv}/bin/python3";
in
pkgsWithGuardrail.testers.runNixOSTest {
  name = "ai-stranded-tool-call";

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
          model_list = [
            {
              model_name = "existing-guardrail-model";
              litellm_params = {
                model = "openai/example";
                guardrails = [ "existing-guardrail" ];
              };
            }
          ];
          strandedToolCall.enable = true;
        };
      };
    };

  nodes.guardrailOff =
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
    machine.wait_until_succeeds("systemctl list-unit-files litellm.service | grep -q litellm.service")
    machine.succeed("systemctl is-enabled litellm.service | grep -q enabled")

    # The guardrail entry reaches the generated LiteLLM config, which is the
    # last --config argument of the unit.
    machine.succeed(
        "config=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& test -n \"$config\" "
        "&& grep -q 'guardrail_name: stranded-tool-calls' \"$config\""
    )
    machine.succeed(
        "config=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& grep -q 'guardrail: callbacks.stranded_tool_calls.StrandedToolCallsCallback' \"$config\" "
        "&& grep -q 'mode: post_call' \"$config\""
    )
    # Every deployment carries the guardrail, and existing guardrails survive.
    machine.succeed(
        "config=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& models=$(grep -c 'model_name:' \"$config\") "
        "&& guarded=$(grep -c '^ *- stranded-tool-calls$' \"$config\") "
        "&& test \"$models\" -gt 0 "
        "&& test \"$guarded\" -eq \"$models\" "
        "&& grep -q '^ *- existing-guardrail$' \"$config\""
    )

    # LiteLLM imports custom guardrails, so the interpreter that runs the
    # service has to see the package.
    machine.succeed(
        "systemctl show litellm -p Environment "
        "| grep -qF 'PYTHONPATH=${pythonSite}'"
    )
    machine.succeed(
        "PYTHONPATH=${pythonSite} ${pythonBin} -c 'import callbacks.stranded_tool_calls'"
    )

    guardrailOff.start()
    guardrailOff.succeed("systemctl list-unit-files litellm.service | grep -q litellm.service")
    guardrailOff.fail(
        "config=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1) "
        "&& grep -q 'stranded-tool-calls' \"$config\""
    )
    guardrailOff.fail(
        "systemctl show litellm -p Environment | grep -qF 'PYTHONPATH='"
    )
  '';
}
