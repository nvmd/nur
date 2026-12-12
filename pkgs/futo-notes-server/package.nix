{
  lib,
  buildGoModule,
  fetchFromGitLab,
  nix-update-script,
}:

buildGoModule (finalAttrs: {
  pname = "futo-notes-server";
  version = "0.8.1";

  src = fetchFromGitLab {
    domain = "gitlab.futo.org";
    owner = "futo-notes";
    repo = "futo-notes-server";
    tag = "v${finalAttrs.version}";
    hash = "sha256-lQNbJPFXF9a6hs2ngLDFCvuY/NiLCy5oMfKf9Hu98xA=";
  };

  vendorHash = "sha256-xIQ9MLzlxQ5CeLoUfAK79clh0VO4sIx/BQGH3pHybvc=";

  # the sync server only
  subPackages = [ "cmd/server" ];

  env.CGO_ENABLED = 0;

  ldflags = [
    "-s"
    "-w"
    "-X main.serverVersion=${finalAttrs.src.tag}"
  ];

  # test all paths regardless how `subPackages` limits what's being built
  preCheck = ''
    unset subPackages
  '';

  postInstall = ''
    mv $out/bin/server $out/bin/futo-notes-server
  '';

  passthru.updateScript = nix-update-script { };

  meta = {
    description = "Self-hosted end-to-end encrypted sync server for FUTO Notes";
    homepage = "https://gitlab.futo.org/futo-notes/futo-notes-server";
    changelog = "https://gitlab.futo.org/futo-notes/futo-notes-server/-/blob/${finalAttrs.src.tag}/CHANGELOG.md";
    license = lib.licenses.sfl;
    maintainers = with lib.maintainers; [ kazenyuk ];
    mainProgram = "futo-notes-server";
  };
})
