{
  config,
  pkgs,
  lib,
  ...
}:
let
  createDevtools = { package, env }:{
    command = lib.getExe' package "mcp-devtools";
    args = [ ];
    env = env;
  };
  devtoolsArgsMinimal = {
    package = pkgs.my.mcp-server-devtools;
    env =  {
      ENABLE_ADDITIONAL_TOOLS = lib.concatStringsSep "," [
        "memory"
        "sequential-thinking" # instead of think
        "security"
        "security_override"
      ];
      DISABLED_FUNCTIONS = lib.concatStringsSep "," [
        "calculator"
        "find_long_files"
        "devtools_help"
        "think"
      ];
    };
  };
  devtoolsArgsLocalWebSearch = {
    package = pkgs.my.mcp-server-devtools;
    env =  devtoolsArgsMinimal.env // {
      # TODO: refactor to support the changing of these URLs without needing to override the whole package
      SEARXNG_BASE_URL = "http://localhost:16060";
    };
  };
  devtoolsArgsAll = {
    package = pkgs.my.mcp-server-devtools.withPackages [
      # TODO: enable after NixOS 26.05
      # # For docling override
      # (pkgs.unstable.python3Packages.toPythonApplication (pkgs.unstable.python3Packages.docling.override { # for process_document tool
      #   docling-parse = pkgs.unstable.python3Packages.docling-parse.overrideAttrs (old: {
      #     meta.broken = false; # TODO: remove after NixOS 26.05
      #   });
      # }))
    ];
    env =  {
      # TODO: refactor to support the changing of these URLs without needing to override the whole package
      SEARXNG_BASE_URL = "http://localhost:16060";
      ENABLE_ADDITIONAL_TOOLS = devtoolsArgsMinimal.env.ENABLE_ADDITIONAL_TOOLS + "," + (lib.concatStringsSep "," [
        "github"
        "code_skim"
        "pdf"
        "excel"
      ]);
      DISABLED_FUNCTIONS = devtoolsArgsMinimal.env.DISABLED_FUNCTIONS;
    };
  };
in
{
  arxiv = {
    command = lib.getExe pkgs.my.mcp-server-arxiv;
    args = [ ];
  };
  devtools-minimal = createDevtools devtoolsArgsMinimal;
  devtools-local-web-search = createDevtools devtoolsArgsLocalWebSearch;
  devtools-all = createDevtools devtoolsArgsAll;
  git = {
    command = lib.getExe pkgs.mcp-server-git;
    args = [ ];
  };
  nixos = {
    command = lib.getExe pkgs.unstable.mcp-nixos;
    args = [ ];
  };
  excel = {
    command = lib.getExe pkgs.my.mcp-server-excel;
    args = [ "stdio" ];
  };
  playwright = {
    # Use ungoogled-chromium
    command = lib.getExe pkgs.unstable.playwright-mcp;
    args = [
      "--executable-path"
      "${lib.getExe pkgs.unstable.ungoogled-chromium}"
      "--isolated"
    ];
  };
  "pdf-reader" = {
    command = lib.getExe pkgs.my.mcp-server-pdf-reader;
    args = [ ];
  };
  markitdown = {
    command = lib.getExe pkgs.unstable.markitdown-mcp;
    args = [ ];
  };
  ocr = {
    command = lib.getExe pkgs.my.mcp-server-ocr;
    args = [ ];
  };
  quickchart = {
    command = lib.getExe pkgs.my.mcp-server-quickchart;
    args = [ ];
  };
  jetbrains = {
    command = lib.getExe pkgs.my.mcp-server-jetbrains;
    args = [ ];
  };
  serena = {
    command = lib.getExe pkgs.my.serena;
    args = [
      "start-mcp-server"
      "--enable-web-dashboard"
      "false"
    ];
  };
  atlassian = {
    # TODO: may be able to replace to "url"
    command = lib.getExe pkgs.mcp-remote;
    args = [
      "https://mcp.atlassian.com/v1/sse"
    ];
  };
  azure-devops = {
    command = lib.getExe pkgs.my.mcp-server-azure-devops;
    args = [
      "!! input your organization manually !!!"
    ];
  };
  github = {
    url = "https://api.githubcopilot.com/mcp/";
  };
  spec-workflow = {
    command = lib.getExe pkgs.my.mcp-server-spec-workflow;
    args = [
      "/path/to/your/project"
      "--AutoStartDashboard"
    ];
  };
  lsp = {
    command = lib.getExe pkgs.unstable.mcp-language-server;
    args = [
      "!! input your project path manually !!!"
    ];
  };
  mysql = {
    command = lib.getExe pkgs.my.mcp-server-mysql;
    args = [ ];
    env = {
      MYSQL_HOST = "127.0.0.1";
      MYSQL_PORT = "3306";
      MYSQL_USER = "root";
      MYSQL_PASS = "your_password";
      MYSQL_DB = "your_database";
      ALLOW_INSERT_OPERATION = "false";
      ALLOW_UPDATE_OPERATION = "false";
      ALLOW_DELETE_OPERATION = "false";
    };
  };
  wireshark = {
    command = lib.getExe pkgs.my.mcp-server-wireshark;
    args = [ ];
  };
  textlint = lib.optionalAttrs config.my.home.documentation.enable {
    command = "${config.my.home.documentation.executablePath}/bin/textlint";
    args = [
      "--mcp"
    ];
  };
  yfinance = {
    command = lib.getExe pkgs.my.mcp-server-yfinance;
    args = [ ];
  };
  investor-agent = {
    command = lib.getExe pkgs.my.mcp-server-investor-agent;
    args = [ ];
  };
  wakapi = {
    env = {
      WAKAPI_URL = "http://localhost:3000";
      WAKAPI_API_KEY = "your-api-key";
    };
    command = lib.getExe (builtins.getFlake "github:impure0xntk/mcp-wakapi/85c2ac01e4926b00d3a709538d492cfbf813e1e1")
    .packages.x86_64-linux.default;
    args = [ ];
  };
  notediscovery = {
    # Add NOTEDISCOVERY_ URL
    command = pkgs.my.notediscovery.mcp;
  };
  vscode = {
    # see the bottom of this file
    command = lib.getExe pkgs.mcp-remote;
    args = [
      "http://localhost:13001/mcp"
    ];
  };
  vscode-debug = {
    command = lib.getExe pkgs.mcp-remote;
    args = [ # see home-manager-base/modules/ai/default.nix
      "http://localhost:23001/mcp"
    ];
  };
  nix-sandbox = {
    # Patched server from nix-pkgs (pkgs.my.nix-sandbox-mcp): supports
    # NIX_BUILD_OPTIONS for extra `nix build` flags passed to NIX_SANDBOX_ENVS builds.
    command = lib.getExe pkgs.my.nix-sandbox-mcp;
    args = [ "--stdio" ];
    env = let basePath = "github:impure0xntk/nixos-base?dir=modules/mcp/nix-sandbox-mcp"; in {
      NIX_SANDBOX_ENVS = "${basePath}#data-science,${basePath}#nix-tools";
      NIX_BUILD_OPTIONS = "--no-write-lock-file";
    };
  };
  nvd = {
    command = lib.getExe pkgs.my.mcp-server-cve-search-nvd;
    args = [ ];
  };
  circl = {
    command = lib.getExe pkgs.my.mcp-server-cve-search-circl;
    args = [ ];
  };
  edgartools = {
    command = lib.getExe pkgs.my.mcp-server-edgartools;
    args = [ ];
    env = {
      # SEC requires a declared identity on EDGAR requests; override per machine.
      EDGAR_IDENTITY = "Your Name your@example.com";
    };
  };
  google-trends = {
    # In-tree RSS-backed server (no API key, stdio only).
    command = lib.getExe pkgs.my.mcp-server-google-trends;
    args = [ ];
    env = {
      MCP_TRANSPORT = "stdio";
    };
  };
  yahoo-realtime-search = {
    command = lib.getExe pkgs.my.mcp-server-yahoo-realtime-search;
    args = [ ];
  };
}
