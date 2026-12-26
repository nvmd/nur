# bluez's Bluetooth controller emulator, not built by nixpkgs' bluez (needs
# --enable-testing): `btvirt -t` serves one emulated dual-mode (BR/EDR and LE)
# controller per TCP connection, and the emulated controllers reach each other
{
  lib,
  bluez,
  fetchpatch,
}:
bluez.overrideAttrs (old: {
  pname = "btvirt";
  # btvirt 5.87 uses freed memory while devices are discovered, and crashes at
  # random (SIGBUS), taking all emulated controllers down. fixed in 5.88
  patches =
    (old.patches or [ ])
    ++ lib.optionals (lib.versionOlder old.version "5.88") [
      # an event is pending for a timer that was just removed, e.g. by
      # "Inquiry Cancel"
      (fetchpatch {
        url = "https://github.com/bluez/bluez/commit/c2ef55e49f2b9340ea7b9446ed69a017b386dadc.patch";
        hash = "sha256-3myewQ3qjFN/0rJkHJY08tbt/i+tp6u4nmpVuRHBl4U=";
      })
      # an inquiry reaches its time limit: the limit's timer is freed while its
      # callback runs
      (fetchpatch {
        url = "https://github.com/bluez/bluez/commit/e271e0adae507c36ae20c71b7127df7d7ee12e15.patch";
        hash = "sha256-UbyyEX6fACpNANqHYR7flNhTZZl70rUCyZKKr/qbxe8=";
      })
    ];
  configureFlags = old.configureFlags ++ [ "--enable-testing" ];
  buildFlags = [ "emulator/btvirt" ];
  doCheck = false;
  doInstallCheck = false;
  outputs = [ "out" ];
  installPhase = ''
    runHook preInstall
    install -Dm755 emulator/btvirt $out/bin/btvirt
    runHook postInstall
  '';
  postInstall = "";
  postFixup = "";
  meta = old.meta // {
    mainProgram = "btvirt";
  };
})
