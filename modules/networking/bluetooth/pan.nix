{
  config,
  lib,
  pkgs,
  utils,
  ...
}:

let
  cfg = config.networking.bluetooth.pan;

  adapterPath = "/org/bluez/${cfg.adapter}";
  adapterDevice = "sys-subsystem-bluetooth-devices-${cfg.adapter}.device";
  bridgeDevice = "sys-subsystem-net-devices-${utils.escapeSystemdPath cfg.bridge}.device";

  # the bluez-tools units stop and start together with bluetoothd and the
  # adapter: neither bt-network nor bt-agent notices a restart of bluetoothd
  # (BlueZ drops their registrations then) or a disappearing adapter
  bindToBluez = {
    after = [
      "bluetooth.service"
      adapterDevice
    ];
    bindsTo = [
      "bluetooth.service"
      adapterDevice
    ];
    partOf = [ "bluetooth.service" ];
    wantedBy = [
      "bluetooth.service"
      adapterDevice
    ];
    serviceConfig = {
      # stop with SIGKILL, so that the stop does not take 25 s after bluetoothd
      # has exited:
      # * on SIGTERM, bt-network and bt-agent call bluetoothd to unregister
      # * if the bluetoothd is already gone, that call makes D-Bus start
      #   bluetooth.service (D-Bus activation), only for its unit to stop again
      # * the call ends at the D-Bus timeout of 25 s
      # BlueZ drops the NAP and agent registrations when the process exits, so
      # nothing is left registered
      KillSignal = "SIGKILL";
      # keeps the SIGKILL from counting as a failure
      SuccessExitStatus = "SIGKILL";
    };
  };

  # prepares the controller before the pairing agent registers
  adapterPrepare = pkgs.writeShellApplication {
    name = "bluetooth-pan-adapter-prepare";
    runtimeInputs = [
      pkgs.systemd
      pkgs.coreutils
      pkgs.gnugrep
      config.hardware.bluetooth.package
    ];
    text = builtins.readFile ./pan-adapter-prepare.sh;
  };
in
{
  options.networking.bluetooth.pan = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      example = true;
      description = ''
        Whether to enable the Bluetooth PAN network access point (NAP):
        * Bluetooth clients pair with the host, connecting to its
          personal area network (PAN)
        * only the host and the PAN (when `.isolateClients = false`) are
          reachable, no traffic routes are announced

        The module enables systemd-networkd for the bridge and its ports, none
        of them required for online.
        On a host where networkd manages no other link that is required for
        online, you may want to set `systemd.network.wait-online.enable = false`
        to avoid `systemd-networkd-wait-online` waiting for its 120 s timeout
        and failing whenever some unit wants `network-online.target`.

        Interfaces:
        - bridge (`pan0`) is created and configured by systemd-networkd:
          address and DHCP server
        - bluetoothd creates one `bnepN` interface per connected client and
          adds it to the bridge. networkd keeps it there (`Bridge=`) and sets
          its isolation
      '';
    };

    adapter = lib.mkOption {
      type = lib.types.strMatching "hci[0-9]+";
      default = "hci0";
      description = "Bluetooth controller that offers the NAP.";
    };

    bridge = lib.mkOption {
      type = lib.types.str;
      default = "pan0";
      description = ''
        Bridge interface created by systemd-networkd. bluetoothd adds the
        `bnep*` interface for each connected client.
      '';
    };

    address = lib.mkOption {
      type = lib.types.str;
      default = "10.0.1.1/24";
      example = "192.168.44.1/24";
      description = ''
        Address of the host on the bridge, in CIDR notation. The DHCP server
        hands out addresses from this subnet.
      '';
    };

    dhcpServer = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether systemd-networkd runs a DHCP server on the bridge. It announces
        neither a router nor DNS servers: clients reach the host's subnet only
        and keep their own default route.
      '';
    };

    powerOnBoot = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether the Bluetooth controller is powered on at boot. Sets
        `hardware.bluetooth.powerOnBoot`.

        * With `true`, the PAN's pairing agent also powers the controller on
          whenever it starts.
        * With `false`, a controller that is off stays off: the PAN is available
          while something else has powered the controller on (e.g.
          `bluetoothctl power on`).
          bluetoothd powers the controller off when it stops, so it is off again
          after a restart of bluetoothd.
      '';
    };

    isolateClients = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether connected clients are isolated from each other:
        - `true`: the bridge forwards no traffic between two client ports.
          Clients still reach the host.
        - `false`: all clients share one network segment.
      '';
    };

    pairing = {
      mode = lib.mkOption {
        type = lib.types.enum [ "always" ];
        default = "always";
        description = ''
          When devices can pair with the host:
          - `always`: the host is discoverable and pairable at all times
        '';
      };

      method = lib.mkOption {
        type = lib.types.enum [ "just-works" ];
        default = "just-works";
        description = ''
          How a device pairs with the host:
          - `just-works`: Secure Simple Pairing (SSP) without a code. Any
            device in range can pair. The client may ask its user to confirm.
        '';
      };
    };

    disableInputPlugins = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Disable bluetoothd's `input` and `hog` plugins, so that a paired device
        cannot connect as a Bluetooth keyboard or mouse.

        This helps mitigate a security risk: the pairing agent authorizes every
        service of a paired device, and with open pairing/`just-works` any
        device in range can pair. Such a device could be a malicious "input device".

        Set to `false` to use Bluetooth keyboards and mice on the host.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        # NixOS defines the dhcpcd service only when dhcpcd is to run
        assertion = config.networking.useNetworkd || !(config.systemd.services ? dhcpcd);
        message = ''
          networking.bluetooth.pan configures its bridge with
          systemd-networkd, which would compete with dhcpcd for the other
          interfaces: use `networking.useNetworkd = true` or NetworkManager.
        '';
      }
    ];

    hardware.bluetooth = {
      # bluetoothd provides the NAP and the pairing
      enable = true;
      inherit (cfg) powerOnBoot;

      disabledPlugins = lib.optionals cfg.disableInputPlugins [
        "input"
        "hog"
      ];

      settings.General = {
        DiscoverableTimeout = lib.mkDefault 0;
        PairableTimeout = lib.mkDefault 0;
        # a client that removed its pairing pairs again while the host still
        # has the old link key: the kernel leaves this re-pairing to
        # bluetoothd, which rejects it with the default "never"
        JustWorksRepairing = lib.mkDefault "always";
      };
    };

    # a crash would leave the PAN down because bluetoothd's unit has
    # no Restart= for some reason
    systemd.services.bluetooth.serviceConfig.Restart = lib.mkDefault "on-failure";

    systemd.network = {
      enable = true;
      netdevs."40-${cfg.bridge}".netdevConfig = {
        Kind = "bridge";
        Name = cfg.bridge;
      };

      networks."40-${cfg.bridge}" = {
        matchConfig.Name = cfg.bridge;
        address = [ cfg.address ];
        networkConfig = {
          # keep the address while no client is connected
          ConfigureWithoutCarrier = true;
          DHCPServer = cfg.dhcpServer;
        };
        dhcpServerConfig = lib.mkIf cfg.dhcpServer {
          EmitRouter = false;
          EmitDNS = false;
        };
        linkConfig.RequiredForOnline = "no";
      };

      networks."40-bnep" = {
        matchConfig.Name = "bnep*";
        networkConfig.Bridge = cfg.bridge;
        bridgeConfig.Isolated = cfg.isolateClients;
        linkConfig.RequiredForOnline = "no";
      };
    };

    # let networkd continue managing the bridge and its ports as configured above
    networking.networkmanager.unmanaged = lib.mkIf config.networking.networkmanager.enable [
      "interface-name:${cfg.bridge}"
      "interface-name:bnep*"
    ];

    networking.firewall.interfaces.${cfg.bridge}.allowedUDPPorts = lib.optional cfg.dhcpServer 67;

    systemd.services.bluetooth-pan-nap = lib.mkMerge [
      bindToBluez
      {
        description = "Bluetooth PAN network access point on ${cfg.bridge}";
        after = [ bridgeDevice ];
        bindsTo = [ bridgeDevice ];
        wantedBy = [ bridgeDevice ];
        serviceConfig = {
          # BlueZ keeps the NAP registered while the registering process runs
          ExecStart = "${pkgs.bluez-tools}/bin/bt-network --adapter=${cfg.adapter} --server nap ${cfg.bridge}";
          Restart = "on-failure";
          RestartSec = 3;
        };
      }
    ];

    systemd.services.bluetooth-pan-agent = lib.mkMerge [
      bindToBluez
      {
        description = "Bluetooth pairing agent for the PAN";
        serviceConfig = {
          ExecStartPre =
            let
              options = lib.cli.toCommandLineShellGNU { } { leave-off = !cfg.powerOnBoot; };
            in
            "${lib.getExe adapterPrepare} ${cfg.adapter} ${options}";
          ExecStart = "${pkgs.bluez-tools}/bin/bt-agent --capability=NoInputNoOutput";
          Restart = "on-failure";
          RestartSec = 3;
          # bounds ExecStartPre, mostly its wait for bluetoothd to publish the
          # adapter. after a timeout, Restart= starts the agent again
          TimeoutStartSec = 30;
        };
      }
    ];

    systemd.services.bluetooth-pan-adapter = lib.mkMerge [
      bindToBluez
      {
        description = "Bluetooth PAN adapter setup: pairing mode";
        after = [ "bluetooth-pan-agent.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          # Enforce pairing.mode = "always": make the adapter pairable and
          # discoverable
          # Properties stay enabled indefinitely, because both
          # `hardware.bluetooth.settings
          # .{PairableTimeout,DiscoverableTimeout} = 0` (see above)
          ExecStart =
            let
              setAdapterPropertyCmd =
                property:
                "${pkgs.systemd}/bin/busctl --system set-property org.bluez ${adapterPath} org.bluez.Adapter1 ${property}";
            in
            [
              (setAdapterPropertyCmd "Pairable b true")
              (setAdapterPropertyCmd "Discoverable b true")
            ];
        };
      }
    ];
  };
}
