{
  bind = ./services/bind;
  bluetooth-pan = ./networking/bluetooth/pan.nix;
  mktxp = ./services/mktxp.nix;
  oci-registry = ./nvmd/oci-registry;
  unattended-boot-luks-keyfile = ./boot/initrd/unattended-boot-luks-keyfile.nix;
}
