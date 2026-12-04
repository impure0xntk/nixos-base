# Detects and masks secrets in LiteLLM traffic via gitleaks.
# LiteLLM's built-in `hide-secrets` integration is Enterprise-only, so we
# register this upstream project as a custom guardrail instead.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.system.ai.proxy;
  cfgCm = cfg.contentModeration;

  guardrail = cfgCm.package;

  auditLogDir = dirOf cfgCm.auditLogPath;

  # null keeps the config bundled with the guardrail package. A generated store
  # path is fine under ProtectSystem=strict, so this needs no write exemption.
  gitleaksConfigPath =
    if cfgCm.gitleaksConfig == null then null else lib.my.toToml cfgCm.gitleaksConfig;

  # LiteLLM resolves custom guardrails by importing them, so the package must sit
  # in the interpreter that runs litellm; PATH alone is not enough.
  pythonEnv = (pkgs.unstable.python3.withPackages (py: [ guardrail ])).overrideAttrs (_: {
    ignoreCollisions = true;
  });
in
{
  options.my.system.ai.proxy.contentModeration = {
    enable = lib.mkEnableOption "Whether to enable content moderation for the LiteLLM proxy";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.my.litellm-guardrail-secret-mask;
      defaultText = "pkgs.my.litellm-guardrail-secret-mask";
      description = "Package providing the content moderation guardrail.";
    };
    auditLogPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/litellm/content-moderation.jsonl";
      description = ''
        Path of the guardrail audit log. It records rule ids only, never the
        secret material itself, so the file is safe to keep next to the service.
      '';
    };
    gitleaksConfig = lib.mkOption {
      type = lib.types.nullOr lib.types.attrs;
      default = null;
      description = ''
        Custom gitleaks TOML config as an attrset, rendered to a store path and
        passed as `gitleaks_config`. `null` uses the config bundled with the
        guardrail package, which already declares the generic rules and an
        anchored placeholder allowlist.

        Set this to tighten or extend detection. Prefer anchored allowlist
        regexes (`^...$`): an unanchored pattern also drops a real credential
        that merely contains the placeholder word.
      '';
      example = {
        title = "litellm-secret-mask";
        allowlist = {
          regexes = [ ''^\$\{[A-Z_]+\}$'' ];
        };
        rules = [
          {
            id = "internal-token";
            regex = "internal-[A-Za-z0-9]{20,}";
            keywords = [ "internal-" ];
          }
        ];
      };
    };
  };

  config = lib.mkIf cfgCm.enable {
    services.litellm.environment.PYTHONPATH = "${pythonEnv}/${pythonEnv.sitePackages}";

    systemd.services.litellm.serviceConfig = {
      # compression.nix already hardens the unit with ProtectSystem=strict, so only
      # this path stays writable; without it the audit write is silently dropped.
      ReadWritePaths = [ auditLogDir ];
      # ReadWritePaths only lifts the sandbox for a path that already exists, and
      # nothing else creates this one, so the unit has to own the directory too.
      StateDirectory = [ auditLogDir ];
    };

    my.system.ai.proxy.settings.guardrails = [
      {
        guardrail_name = "content-moderation";
        litellm_params = {
          guardrail = "litellm_guardrail_secret_mask.SecretMaskGuardrail";
          # post_call is required as well: without it responses never get masked,
          # and it is the only hook that sees a streaming chunk.
          mode = [
            "pre_call"
            "post_call"
          ];
          # Required; without it the hooks never run.
          default_on = true;
          on_detection = "mask";
          scan_scope = "both";
          audit_log_path = cfgCm.auditLogPath;
          # Explicit beats relying on PATH: the service sandbox has no gitleaks.
          gitleaks_binary = lib.getExe pkgs.unstable.gitleaks;
        }
        // lib.optionalAttrs (gitleaksConfigPath != null) {
          gitleaks_config = gitleaksConfigPath;
        };
      }
    ];
  };
}
