# The module adds `services.bind.views`, replaces the original one
# * `bind.nix` is a modified copy of nixos/modules/services/networking/bind.nix
#   at nixpkgs a58cef1c584c
# * on 26.11 it also brings `Type=notify-reload` and `Restart=always`
#   (as already done in nixpkgs/master)
{
  disabledModules = [ "services/networking/bind.nix" ];
  imports = [ ./bind.nix ];
}
