{
  pkgs,
  nixpkgsLib,
  bindModule,
}:
let
  lib = nixpkgsLib;

  evalSystem =
    bind:
    lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        bindModule
        {
          services.bind = bind // {
            enable = true;
          };
        }
      ];
    };

  # only messages of the failed assertions about `services.bind`
  failures =
    bind:
    lib.filter (lib.hasInfix "services.bind") (
      map (a: a.message) (lib.filter (a: !a.assertion) (evalSystem bind).config.assertions)
    );

  mkCheck =
    name: ok: message:
    pkgs.runCommandLocal "bind-eval-${name}" {
      result = lib.throwIfNot ok message "ok";
    } "touch $out";

  check =
    name: bind: expected:
    let
      actual = failures bind;
    in
    mkCheck name (
      lib.length actual == lib.length expected
      && lib.all lib.id (lib.zipListsWith lib.hasInfix expected actual)
    ) "unexpected assertions: ${builtins.toJSON actual}";

  zone = {
    master = true;
    file = "/var/dns/example.test";
  };
  matchClients = [ "any" ];
in
{
  # the assertion about `zones` must not affect configurations without views
  zones-without-views = check "zones-without-views" {
    zones."example.test" = zone;
  } [ ];

  zones-outside-views = check "zones-outside-views" {
    zones."example.test" = zone;
    views.a = { inherit matchClients; };
  } [ "Move these zones into a view: example.test" ];

  same-order = check "same-order" {
    views = {
      a = { inherit matchClients; };
      b = { inherit matchClients; };
    };
  } [ "a = 1000, b = 1000" ];

  # an entry with options mixed matches neither type, the error should name both
  mixed-zone =
    let
      inherit (evalSystem { }) options;
      zones = (options.services.bind.views.type.getSubOptions [ ]).zones;
    in
    mkCheck "mixed-zone" (
      !(zones.type.nestedTypes.elemType.check (zone // { inView = "b"; }))
    ) "a mixed entry matches one of the two zone types";

  # `ReadWritePaths` is built both from the `services.bind.zones` and
  # `services.bind.views.<name>.zones`
  writable-zone-directory =
    let
      paths =
        bind: lib.flatten (evalSystem bind).config.systemd.services.bind.serviceConfig.ReadWritePaths;
      actual = {
        zones = paths { zones."example.test" = zone; };
        views = paths {
          views.a = {
            inherit matchClients;
            zones."example.test" = zone;
          };
        };
      };
    in
    mkCheck "writable-zone-directory" (lib.all (lib.elem "-/var/dns") (
      lib.attrValues actual
    )) "`/var/dns` is missing in ReadWritePaths: ${builtins.toJSON actual}";
}
