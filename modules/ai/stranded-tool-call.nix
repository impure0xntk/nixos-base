# Fails stranded `tool_calls` responses so LiteLLM's Router treats the
# deployment attempt as failed and retries or falls back within the same
# request.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.system.ai.proxy;
  cfgStranded = cfg.strandedToolCall;

  guardrail = cfgStranded.package;
  guardrailName = "stranded-tool-calls";
in
{
  options.my.system.ai.proxy.strandedToolCall = {
    enable = lib.mkEnableOption "Whether to fail stranded tool_calls responses in the LiteLLM proxy";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.my.litellm-guardrail-stranded-tool-call;
      defaultText = "pkgs.my.litellm-guardrail-stranded-tool-call";
      description = "Package providing the stranded tool_calls guardrail.";
    };
  };

  config = lib.mkIf cfgStranded.enable {
    my.system.ai.proxy.guardrailPackages = [ guardrail ];

    my.system.ai.proxy.guardrails = [
      {
        guardrail_name = guardrailName;
        litellm_params = {
          guardrail = "callbacks.stranded_tool_calls.StrandedToolCallsCallback";
          # Only post_call sees the upstream response that may be stranded.
          mode = "post_call";
        };
      }
    ];

    # The deployment hook only runs when the request carries a top-level
    # `guardrails` list; LiteLLM builds that list from the selected deployment's
    # `litellm_params.guardrails`, so attach this guardrail to every deployment.
    my.system.ai.proxy.deploymentGuardrails = [ guardrailName ];
  };
}
