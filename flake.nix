{
  inputs = {
    nixos.url = "github:Nixos/nixpkgs/nixos-26.11";
    nixpkgs.url = "github:Nixos/nixpkgs/release-26.11";
    nixpkgs-unstable.url = "github:Nixos/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    llm-agents = {
      url = "github:numtide/llm-agents.nix";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    nix-lib = {
      url = "github:impure0xntk/nix-lib";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        nixpkgs-unstable.follows = "nixpkgs-unstable";
        flake-utils.follows = "flake-utils";
      };
    };
    nix-pkgs = {
      url = "github:impure0xntk/nix-pkgs";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        nixpkgs-unstable.follows = "nixpkgs-unstable";
        flake-utils.follows = "flake-utils";
      };
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      flake-utils,
      llm-agents,
      ...
    }:
    flake-utils.lib.eachSystem
      (with flake-utils.lib.system; [ # supported systems
        x86_64-linux
        aarch64-linux
      ])
      (
        system:
        let
          # Inspire: https://github.com/tiredofit/home/blob/main/flake.nix
          pkgs = import nixpkgs {
            inherit system;
            config.allowUnfree = true;
            # nix-pkgs exports one overlay function per system, but nixpkgs
            # requires a list of overlays.
            overlays = [ inputs.nix-pkgs.overlays.${system} ]
            # Add 3rd-party packages as overlays because no overlays are provided.
            ++ [ (final: prev: llm-agents.packages.${system}) ];
          };
          lib = inputs.nix-lib.lib.${system};
        in
        {
          # These modules expects nix-pkgs.pkgsOverlay.${system} .
          # Inject nixpkgs which has nix-pkgs.pkgsOverlay to nixosSystem.
          nixosModules.mySystemModules = {
            imports =
              with inputs;
              [
                nixos-wsl.nixosModules.default
                nix-index-database.nixosModules.nix-index
                home-manager.nixosModules.home-manager
                sops-nix.nixosModules.sops
              ]
              ++ (lib.flatten (lib.forEach [ ./modules ] (path: lib.my.listDefaultNixDirs { inherit path; })));
          };
          nixosModules.mySystemPlatform = {
            native-linux =
              { ... }:
              {
                imports = [ ./platform/native-linux ];
              };
            nspawn =
              { ... }:
              {
                imports = [ ./platform/nspawn ];
              };
            virtualbox-guest =
              { ... }:
              {
                imports = [ ./platform/virtualbox-guest ];
              };
            vm =
              { ... }:
              {
                imports = [ ./platform/vm ];
              };
            wsl =
              { ... }:
              {
                imports = [ ./platform/wsl ];
              };
          };

          checks = import ./tests/modules {
            inherit
              nixpkgs
              pkgs
              lib
              system
              self
              ;
          };
        }
      );
}
