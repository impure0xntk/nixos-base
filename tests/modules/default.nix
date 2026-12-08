args@{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
}:
let
  mkTest = drvPath: import drvPath args;
in
{
  core-default = mkTest ./core/default.nix;
  ai-content-moderation = mkTest ./ai/content-moderation.nix;
  cloud-oci-agent = mkTest ./cloud/oci.nix;
  knowledgebase-notediscovery = mkTest ./knowledgebase/default.nix;
  security-crypto = mkTest ./security/crypto.nix;
  notification-gotify = mkTest ./notification/default.nix;
  web-search-searxng = mkTest ./web-search/default.nix;
  locales-default = mkTest ./locales/default.nix;
  certs-default = mkTest ./certs/default.nix;
  rss-feed-miniflux = mkTest ./rss-feed/default.nix;
  chat-tuwunel = mkTest ./chat/default.nix;
  dns-blocky = mkTest ./dns/default.nix;
  memo-memos = mkTest ./memo/default.nix;
  worklog-wakapi = mkTest ./worklog/default.nix;
  auth-authelia = mkTest ./auth/default.nix;
  users-default = mkTest ./users/default.nix;
  management-agent = mkTest ./management/default.nix;
  task-management-vikunja = mkTest ./task-management/default.nix;
  bookmark-karakeep = mkTest ./bookmark/default.nix;
  develop-nix = mkTest ./develop/default.nix;
  desktop-common = mkTest ./desktop/default.nix;
  # workflow-n8n = mkTest ./workflow/default.nix;
  home-management-homebox = mkTest ./home-management/default.nix;
  core-ntp = mkTest ./core/ntp2.nix;
  develop-common = mkTest ./develop-common/default.nix;
  environments-default = mkTest ./environments/default.nix;
  core-memory-management2 = mkTest ./core-memory/default.nix;
  security-stig = mkTest ./security-stig/default.nix;
  core-minimal2 = mkTest ./core-minimal/default.nix;
  security-clamav = mkTest ./security-clamav/default.nix;
  security-default = mkTest ./security-default/default.nix;
  # ai-compression = mkTest ./ai-compression/default.nix;
  # core-minimal = mkTest ./core/minimal.nix;
  # core-memory-management = mkTest ./core/memory-management.nix;
  # core-ntp = mkTest ./core/ntp.nix;
}
