# Cloud provider integrations.
#
# Each provider lives in its own subdirectory and is pulled in here, so this
# file stays a pure index. `nixosModules.mySystemModules` only picks up
# directories that have a default.nix, which is what makes ./oci load.
#
# Oracle Cloud Infrastructure: Oracle Cloud Agent plus the Bastion readiness
# that managed SSH sessions need. Off by default; see ./oci/default.nix and
# docs/oci-bastion-nixos.md.
{ lib, ... }:
{
  imports = (lib.my.listDirs { path = ./.; });
}
