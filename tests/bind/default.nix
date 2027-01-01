{
  pkgs,
  nixpkgsLib,
  self,
}:
{
  eval = import ./eval.nix {
    inherit pkgs nixpkgsLib;
    bindModule = self.nixosModules.bind;
  };

  views = pkgs.testers.runNixOSTest {
    imports = [ ./views.nix ];
    defaults = self.nixosModules.bind;
  };
}
