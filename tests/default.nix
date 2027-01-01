# Registry of all tests, analogous to nixpkgs' nixos/tests/all-tests.nix.
# Returns a nested attrset of derivations; flake.nix flattens it into `checks`.
{
  pkgs,
  nixpkgsLib,
  self,
}:
{
  bind = import ./bind { inherit pkgs nixpkgsLib self; };
  bluetooth-pan = import ./bluetooth-pan { inherit pkgs nixpkgsLib self; };
  mktxp = import ./mktxp { inherit pkgs nixpkgsLib self; };
  oci-registry = import ./oci-registry { inherit pkgs nixpkgsLib self; };
}
