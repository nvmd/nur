# Tests for the bluetooth-pan NixOS module.
{
  pkgs,
  nixpkgsLib,
  self,
}:
{
  # nixos vm integration tests
  basic = import ./basic.nix { inherit pkgs self; };
}
