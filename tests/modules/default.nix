args@{ nixpkgs, pkgs, lib, system, self }:
let
  mkTest = drvPath: import drvPath args;
in {
  core-default = mkTest ./core/default.nix;
  ai-content-moderation = mkTest ./ai/content-moderation.nix;
  cloud-oci-agent = mkTest ./cloud/oci.nix;
  knowledgebase-notediscovery = mkTest ./knowledgebase/default.nix;
  security-crypto = mkTest ./security/crypto.nix;
  # core-minimal = mkTest ./core/minimal.nix;
  # core-memory-management = mkTest ./core/memory-management.nix;
  # core-ntp = mkTest ./core/ntp.nix;
}
