# virtualbox-guest platform: no test registered.
#
# The platform file imports its virtualbox image profile through a
# `<nixpkgs/nixos/modules/virtualisation/virtualbox-image.nix>` angle
# lookup. Nix resolves that lookup only with --impure, and `nix flake
# check` evaluates checks purely, so any configuration importing this
# platform fails before reaching its assertions. A QEMU VM test cannot
# cover it either: the guest additions never bind under KVM.
#
# Leaving this file documents why the platform has no coverage. Register
# it in ./default.nix once the platform file takes the profile through
# `modulesPath` (or another pure-resolvable path) instead of an angle
# lookup.
{ }
