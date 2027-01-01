* This repository is a Nix/NixOS flake, providing:
  * custom NixOS option modules,
  * packages,
  * overlays
  * library functions
* The repository is aimed to be compatible with and to be accessible via
  [The Nix User Repository (NUR)](https://github.com/nix-community/NUR), having
  the standard directory structure for the NUR repositories
* Please run the tooling you need using `nix-shell` or `nix shell`, `nix develop`, or `nix run`
* After the completion of your task please always check that there're no
  regressions. Run the checks that the environment supports.
  Where NixOS VM tests can run, that is `nix flake check --verbose --print-build-logs`
* In the final report list the checks you ran with their results, and the checks you did not run with the reason
