{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# The nix-sandbox-mcp flake under modules/mcp/ builds the sandbox
# environments the mcp nix-sandbox preset references through
# NIX_SANDBOX_ENVS. Building a sandbox needs network-fetched inputs,
# so evaluate the flake outputs and assert both sandbox packages
# exist with the expected names instead of building them here. The
# upstream nix-sandbox-mcp input is pinned by the inner flake's own
# lock (same rev nix-pkgs pins) and fetched here, since getFlake on
# the unlocked in-tree path is not available in pure evaluation.
# Wiring follows nix-pkgs' nix-sandbox-mcp package: upstream exposes
# plain functions, so jail/agentPkg are assembled here the same way.
let
  sandboxSrc = pkgs.fetchFromGitHub {
    owner = "secbear";
    repo = "nix-sandbox-mcp";
    rev = "a4ad0261834164b00bd1ddb64535620b5d9161c7";
    hash = "sha256-sD+78HXtLTnDQZYL36S5NVPtXk3vEkB1/44vZZHGEoY=";
  };
  jailSrc = pkgs.fetchFromSourcehut {
    owner = "~alexdavid";
    repo = "jail.nix";
    rev = "bf9f49c8118e7a77b68a675dbe26e93e91412066";
    hash = "sha256-buoPpx7moJzAXbLuHAImn6x9fGRdk3x0T57goPv1vnc=";
  };
  jailLib = import "${jailSrc}/lib/default.nix";
  jail = jailLib.init pkgs;
  agentPkg = import "${sandboxSrc}/agent" { inherit pkgs; };
  sandboxFn = import "${sandboxSrc}/nix/lib/mkSandbox.nix" {
    inherit pkgs jail agentPkg;
  };
  # Upstream lib.mkSandbox takes pkgs itself and strips it before
  # forwarding to the curried sandbox function.
  mkSandbox = { pkgs, ... }@args: sandboxFn (builtins.removeAttrs args [ "pkgs" ]);
  sandboxOutputs = (import ../../../modules/mcp/nix-sandbox-mcp/flake.nix).outputs {
    inherit nixpkgs;
    nix-sandbox-mcp.lib.mkSandbox = mkSandbox;
  };
  sandboxPkgs = sandboxOutputs.packages.${system};
  assertions = [
    (lib.assertMsg (sandboxPkgs ? data-science) "nix-sandbox-mcp flake must provide data-science")
    (lib.assertMsg (sandboxPkgs ? nix-tools) "nix-sandbox-mcp flake must provide nix-tools")
    (lib.assertMsg (
      (sandboxPkgs.data-science.name or "") != ""
    ) "data-science sandbox must have a name")
    (lib.assertMsg ((sandboxPkgs.nix-tools.name or "") != "") "nix-tools sandbox must have a name")
  ];
in
lib.throwIfNot (lib.all (a: a) assertions) "nix-sandbox-mcp flake assertions failed" (
  pkgs.runCommand "mcp-nix-sandbox-flake-test" { } ''
    echo "nix-sandbox-mcp flake assertions passed" > $out
    echo "nix-tools: ${sandboxPkgs.nix-tools.name}" >> $out
  ''
)
