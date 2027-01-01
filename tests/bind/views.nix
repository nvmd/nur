# three views, queried over loopback
# * client: matched by the source address
# * destination: matched by the destination address
# * any: matches every query, has to be tried last
{ lib, ... }:
{
  name = "bind-views";

  nodes.machine =
    { pkgs, ... }:
    let
      # the answer is the name of the view
      zone = view: {
        master = true;
        file = pkgs.writeText "example.test-${view}" ''
          $TTL 60
          @ IN SOA ns.example.test. admin.example.test. ( 1 3h 1h 1w 1d )
          @ IN NS ns.example.test.
          ns IN A 127.0.0.1
          @ IN TXT ${view}
        '';
      };
    in
    {
      virtualisation.vlans = [ ];
      environment.systemPackages = [ pkgs.dig ];

      services.bind = {
        enable = true;

        views = {
          # the alphabetical order of the names differs from `order`

          client = {
            order = 10;
            matchClients = [ "127.0.0.2" ];
            zones."example.test" = zone "client";
          };

          destination = {
            order = 20;
            matchClients = [ "any" ];
            matchDestinations = [ "::1" ];
            zones = {
              "example.test" = zone "destination";
              "shared.test" = zone "destination";
            };
          };

          any = {
            order = 30;
            matchClients = [ "any" ];
            zones = {
              "example.test" = zone "any";
              "shared.test".inView = "destination";
            };
            extraConfig = ''
              zone "extra.test" {
                type primary;
                file "${(zone "any").file}";
              };
            '';
          };

        };
      };
    };

  testScript = ''
    def view_of(query):
        return machine.succeed(f"dig +short {query} TXT").strip().strip('"')

    machine.wait_for_unit("bind.service")

    with subtest("a query is answered by the first matching view"):
        t.assertEqual(view_of("-b 127.0.0.2 @127.0.0.1 example.test"), "client")
        t.assertEqual(view_of("@::1 example.test"), "destination")
        t.assertEqual(view_of("@127.0.0.1 example.test"), "any")

    with subtest("a view shares the zone of another view"):
        t.assertEqual(view_of("@127.0.0.1 shared.test"), "destination")

    with subtest("extraConfig is part of its view"):
        t.assertEqual(view_of("@127.0.0.1 extra.test"), "any")
  '';
}
