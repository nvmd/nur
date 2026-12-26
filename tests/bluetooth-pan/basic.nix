# Bluetooth PAN network access point: a client pairs with a host, connects
# to its PAN, gets an address by DHCP and reaches the host's SSH server.
#
# Bluetooth controllers are emulated: the client runs bluez's `btvirt`, every
# node attaches one emulated controller through `btproxy` and /dev/vhci, and
# the emulated controllers reach each other inside `btvirt`.
{ pkgs, self }:
let
  inherit (pkgs) lib;

  # btvirt's TCP server listens on 127.0.0.1 only (emulator/server.c, open_tcp);
  # the client forwards this port to it for the hosts
  btvirtPort = 45551;

  # `pkgs` of the node, not of the test: the test's are darwin's on a mac
  controller =
    server: port:
    { pkgs, ... }:
    {
      systemd.services.btproxy = {
        description = "Emulated Bluetooth controller from btvirt";
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
        # retries until the client's btvirt is reachable
        startLimitIntervalSec = 0;
        serviceConfig = {
          ExecStart = "${pkgs.bluez}/bin/btproxy --connect ${server} --port ${toString port}";
          Restart = "always";
          RestartSec = 2;
        };
      };
    };

  host =
    pan:
    { nodes, ... }:
    {
      imports = [
        self.nixosModules.bluetooth-pan
        (controller nodes.client.networking.primaryIPAddress btvirtPort)
      ];
      networking.bluetooth.pan = pan // {
        enable = true;
      };
      networking.useNetworkd = true;
      services.openssh.enable = true;
      # set explicitly, so that wait-online's 120 s timeout cannot delay the
      # test
      systemd.network.wait-online.enable = false;
    };
in
pkgs.testers.runNixOSTest {
  name = "bluetooth-pan";

  nodes = {
    client =
      { pkgs, ... }:
      let
        btvirt = pkgs.callPackage ./btvirt.nix { };
      in
      {
        imports = [ (controller "127.0.0.1" 45550) ];
        systemd.services.btvirt = {
          wantedBy = [ "multi-user.target" ];
          before = [ "btproxy.service" ];
          serviceConfig.ExecStart = "${lib.getExe btvirt} -t";
        };
        systemd.services.btvirt-forward = {
          wantedBy = [ "multi-user.target" ];
          after = [ "btvirt.service" ];
          serviceConfig.ExecStart = "${lib.getExe pkgs.socat} TCP-LISTEN:${toString btvirtPort},fork,reuseaddr TCP:127.0.0.1:45550";
        };
        networking.firewall.allowedTCPPorts = [ btvirtPort ];

        hardware.bluetooth.enable = true;
        # the client's pairing agent
        systemd.services.client-agent = {
          wantedBy = [ "bluetooth.service" ];
          after = [ "bluetooth.service" ];
          serviceConfig.ExecStart = "${pkgs.bluez-tools}/bin/bt-agent --capability=NoInputNoOutput";
        };

        networking.useNetworkd = true;
        # set explicitly, so that wait-online's 120 s timeout cannot delay the
        # test
        systemd.network.wait-online.enable = false;
        systemd.network.networks."40-bnep" = {
          matchConfig.Name = "bnep*";
          networkConfig.DHCP = "ipv4";
        };
        environment.systemPackages = [ pkgs.netcat ];
      };

    justworks = host { };

    # the controller stays off until the test powers it on
    poweroff = host { powerOnBoot = false; };
  };

  testScript = ''
    from datetime import timedelta

    hosts = [justworks, poweroff]


    def adapter_address(machine):
        out = machine.succeed("busctl get-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Address")
        return out.split('"')[1]


    def device_path(address):
        return "/org/bluez/hci0/dev_" + address.replace(":", "_")


    def bluez_call(path, iface, method, args=""):
        return client.succeed(f"busctl --timeout=120 call org.bluez {path} org.bluez.{iface} {method} {args}")


    def discover(host):
        # discovery stops when bluetoothctl exits; the device object stays
        # for bluetoothd's TemporaryTimeout (30 s)
        path = device_path(addresses[host.name])
        client.wait_until_succeeds(f"bluetoothctl --timeout 15 scan on >/dev/null; busctl get-property org.bluez {path} org.bluez.Device1 Address", timeout=timedelta(seconds=120))


    def pair(host):
        discover(host)
        bluez_call(device_path(addresses[host.name]), "Device1", "Pair")


    def wait_for_pan_units(host):
        for unit in ["bluetooth-pan-nap", "bluetooth-pan-agent", "bluetooth-pan-adapter"]:
            host.wait_for_unit(f"{unit}.service", timeout=timedelta(seconds=120))


    def connect_pan(host):
        out = bluez_call(device_path(addresses[host.name]), "Network1", "Connect", "s nap")
        iface = out.split('"')[1]
        client.wait_until_succeeds(f"ip -4 -o addr show dev {iface} | grep -q 'inet 10.0.1.'", timeout=timedelta(seconds=120))
        client.succeed("nc -z -w 10 10.0.1.1 22")


    def disconnect_pan(host):
        bluez_call(device_path(addresses[host.name]), "Network1", "Disconnect")
        client.wait_until_fails("ip link show bnep0", timeout=timedelta(seconds=60))


    start_all()
    client.wait_for_unit("btvirt-forward.service")
    addresses = {}
    for machine in [client] + hosts:
        machine.wait_until_succeeds("busctl get-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Powered", timeout=timedelta(seconds=600))
        addresses[machine.name] = adapter_address(machine)
    for host in hosts:
        wait_for_pan_units(host)
    for machine in [client, justworks]:
        machine.wait_until_succeeds("busctl get-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Powered | grep -q true", timeout=timedelta(seconds=120))

    with subtest("just-works: a device pairs without a PIN and reaches the host over the PAN"):
        pair(justworks)
        connect_pan(justworks)

    with subtest("isolated clients: networkd isolates the client port that bluetoothd added to the bridge"):
        justworks.succeed("bridge -d link show dev bnep0 | grep -q 'isolated on'")

    with subtest("bluetoothd crash: the PAN units restart and a new connection is accepted"):
        justworks.succeed("systemctl kill --signal=SIGKILL bluetooth.service")
        justworks.wait_until_succeeds("test \"$(systemctl show -P NRestarts bluetooth.service)\" -ge 1", timeout=timedelta(seconds=60))
        wait_for_pan_units(justworks)
        # the kernel keeps the BNEP session of the existing connection;
        # a new connection needs the NAP registered again
        disconnect_pan(justworks)
        connect_pan(justworks)
        disconnect_pan(justworks)

    with subtest("powerOnBoot = false: the PAN starts and leaves the controller off, a device pairs once it is on"):
        poweroff.succeed("busctl get-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Powered | grep -q false")
        poweroff.succeed("bluetoothctl power on")
        pair(poweroff)
        connect_pan(poweroff)
  '';
}
