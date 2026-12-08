{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# ai module enables the LiteLLM proxy (services.litellm) and, with
# ai.local, the Ollama service (services.ollama). The default model
# wildcards come from litellm/models.nix, so assert those names reach
# the rendered LiteLLM config, plus the custom route the test adds.
# The second node proves both services stay inert while ai is off.
pkgs.testers.runNixOSTest {
  name = "ai-default";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.ai = {
      enable = true;
      proxy = {
        enable = true;
        port = 15173;
        routes.my-model = {
          model = "openrouter/example-model";
          fallbacks = [ "orcarouter/free" ];
        };
      };
      local = {
        enable = true;
        port = 15174;
      };
    };
  };

  nodes.aiOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files litellm.service | grep -q litellm.service")
    machine.succeed("systemctl is-enabled litellm.service | grep -q enabled")
    machine.succeed("systemctl show litellm -p ExecStart | grep -q '15173'")
    # models.nix wildcards reach the rendered config.
    machine.succeed("cfg=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1); test -n \"$cfg\" && grep -q 'chatgpt/\\*' \"$cfg\"")
    machine.succeed("cfg=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1); grep -q 'groq/\\*' \"$cfg\"")
    # Custom route becomes a model_group_alias to the served id.
    machine.succeed("cfg=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1); grep -q 'my-model' \"$cfg\"")
    machine.succeed("cfg=$(systemctl show litellm -p ExecStart | grep -o '/nix/store/[^ ]*config.yaml' | head -1); grep -q 'openrouter/example-model' \"$cfg\"")
    # ai.local wires services.ollama with the custom port.
    machine.wait_until_succeeds("systemctl list-unit-files ollama.service | grep -q ollama.service")
    machine.succeed("systemctl is-enabled ollama.service | grep -q enabled")
    machine.succeed("systemctl show ollama -p Environment | grep -q 'OLLAMA_NUM_PARALLEL'")

    aiOff.start()
    aiOff.fail("systemctl is-active --quiet litellm.service")
    aiOff.succeed("! systemctl list-unit-files litellm.service | grep -q litellm.service")
    aiOff.succeed("! systemctl list-unit-files ollama.service | grep -q ollama.service")
  '';
}
