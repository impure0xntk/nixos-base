{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.my.system.ai;
  cfgProxy = config.my.system.networks.proxy;

  defaultModels = import ./litellm/models.nix { inherit lib; };

  # Routes become `router_settings.model_group_alias` + `router_settings.fallbacks`.
  # The target stays a served id (e.g. `openrouter/...`) so the provider wildcard
  # deployment still owns the api key; only the alias is new to LiteLLM.
  model_group_alias = lib.mapAttrs (_: route: route.model) cfg.proxy.routes;
  fallbacks = lib.mapAttrsToList (name: route: { ${name} = route.fallbacks; }) (
    lib.filterAttrs (_: route: route.fallbacks != [ ]) cfg.proxy.routes
  );

  attachDeploymentGuardrails =
    model:
    let
      litellmParams = model.litellm_params or { };
      existing = litellmParams.guardrails or [ ];
      existingList =
        if builtins.isList existing then existing else lib.optional (existing != null) existing;
    in
    model
    // {
      litellm_params = litellmParams // {
        guardrails = lib.unique (existingList ++ cfg.proxy.deploymentGuardrails);
      };
    };

  settingsDefault = {
    litellm_settings = {
      num_retries = 3;
      cache = true;
      cache_params = {
        type = "local";
        # type = "disk";
        # disk_cache_dir = "/tmp/litellm-cache";
      };
      drop_params = true;

      thought_signature_in_tool_call_id = false; # for gemini
    };
    model_list = cfg.proxy.model_list ++ defaultModels;
    router_settings = {
    }
    // lib.optionalAttrs (model_group_alias != { }) { inherit model_group_alias; }
    // lib.optionalAttrs (fallbacks != [ ]) { inherit fallbacks; };
  };

  # LiteLLM initializes guardrails only from the top-level `guardrails` key;
  # a `router_settings.guardrails` entry is not a Router argument and is
  # dropped with a warning, so the guardrail would never register.
  settingsTop = lib.optionalAttrs (cfg.proxy.guardrails != [ ]) {
    guardrails = cfg.proxy.guardrails;
  };
  settingsMerged = lib.recursiveUpdate settingsDefault cfg.proxy.settings;
  settingsWithDeploymentGuardrails =
    if cfg.proxy.deploymentGuardrails == [ ] then
      settingsMerged
    else
      settingsMerged
      // {
        model_list = map attachDeploymentGuardrails (settingsMerged.model_list or [ ]);
      };
  settingsAll = settingsWithDeploymentGuardrails // settingsTop;

  guardrailPythonEnv =
    (pkgs.unstable.python3.withPackages (py: cfg.proxy.guardrailPackages)).overrideAttrs
      (_: {
        ignoreCollisions = true;
      });
in
{
  options.my.system.ai = {
    enable = lib.mkEnableOption "Whether to enable AI features.";
    proxy = {
      enable = lib.mkEnableOption "Whether to enable proxy for AI services";
      host = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1";
        description = "Host for the LiteLLM API server.";
      };
      port = lib.mkOption {
        type = lib.types.int;
        default = 1173;
        description = "Port for the LiteLLM API server.";
      };
      # Submodules each contribute their own guardrail entry, so this is a list
      # option rather than a key inside `settings`: as an attrs key the two
      # definitions overwrite each other and only the last one survives.
      guardrails = lib.mkOption {
        type = lib.types.listOf lib.types.attrs;
        default = [ ];
        description = "LiteLLM guardrail entries contributed by the ai submodules.";
      };
      # Some guardrails (for example post_call deployment hooks) only run when
      # the selected deployment carries their name in litellm_params.guardrails.
      deploymentGuardrails = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Guardrail names attached to every LiteLLM model deployment.";
      };
      guardrailPackages = lib.mkOption {
        type = lib.types.listOf lib.types.package;
        default = [ ];
        description = "Python packages providing LiteLLM custom guardrails.";
      };
      settings = lib.mkOption {
        type = lib.types.attrs;
        default = { };
        description = "LiteLLM settings. This outputs to yaml.";
      };
      model_list = lib.mkOption {
        type = lib.types.listOf lib.types.attrs;
        default = [ ];
        description = "List of models to be enabled in LiteLLM.";
      };
      routes = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule {
            options = {
              model = lib.mkOption {
                type = lib.types.str;
                description = ''
                  Served model id this name resolves to. Keep a provider-prefixed id
                  (for example `openrouter/...`) so an existing wildcard deployment
                  owns the credentials; a bare id needs its own deployment.
                '';
              };
              fallbacks = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = ''
                  Models tried in order when `model` fails. Names resolve the same way
                  as a request, so provider wildcards keep their prefix (use
                  `orcarouter/free`, never `orcarouter/orcarouter/free`).
                '';
              };
            };
          }
        );
        default = { };
        description = "Custom LiteLLM model names with optional fallbacks.";
        example = {
          "my/free" = {
            model = "openrouter/baidu/ernie-5.5-flash-preview:free";
            fallbacks = [ "orcarouter/orcarouter/free" ];
          };
        };
      };
      environmentFilePath = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Path to the environment file containing API keys for LiteLLM.";
      };
    };
  };

  imports = [
    ./local.nix
    ./compression.nix
    ./content-moderation.nix
    ./stranded-tool-call.nix
  ];

  config = lib.mkIf cfg.enable {
    # Litellm needs host environment: some models such as Github Copilot needs auth by hand
    services.litellm = {
      enable = cfg.proxy.enable;
      package = pkgs.unstable.litellm;
      settings = settingsAll;
      host = cfg.proxy.host;
      port = cfg.proxy.port;
      environmentFile = cfg.proxy.environmentFilePath;

      environment = {
        ANONYMIZED_TELEMETRY = "False";
        DO_NOT_TRACK = "True";
        SCARF_NO_ANALYTICS = "True";
        DISABLE_ADMIN_UI = "True";
        NO_DOCS = "True";
        HOME = config.systemd.services.litellm.serviceConfig.WorkingDirectory;

        LITELLM_DANGEROUSLY_PERMIT_WEAK_OR_UNSET_MASTER_KEY = "true";

        CHATGPT_TOKEN_DIR = "/var/lib/litellm/chatgpt";
        GITHUB_COPILOT_TOKEN_DIR = "/var/lib/litellm/github_copilot";
      }
      // (lib.optionalAttrs (cfg.proxy.guardrailPackages != [ ]) {
        PYTHONPATH = "${guardrailPythonEnv}/${guardrailPythonEnv.sitePackages}";
      })
      // (lib.optionalAttrs (cfgProxy != "") {
        HTTPS_PROXY = cfgProxy;
      });
    };
  };
}
