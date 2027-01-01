{
  config,
  lib,
  pkgs,
  ...
}:
let

  cfg = config.services.bind;

  bindPkg = config.services.bind.package;

  bindUser = "named";

  bindZoneCoerce =
    list:
    builtins.listToAttrs (
      lib.forEach list (zone: {
        name = zone.name;
        value = zone;
      })
    );

  bindRndcMacType = "hmac-sha256";

  bindRndcKeyFile = "/etc/bind/rndc.key";

  bindNamedExe = lib.getExe' bindPkg "named";

  bindRndcExe = lib.getExe' bindPkg "rndc";

  bindZoneOptions =
    { name, config, ... }:
    {
      options = {
        name = lib.mkOption {
          type = lib.types.str;
          default = name;
          description = "Name of the zone.";
        };
        master = lib.mkOption {
          description = "Master=false means slave server";
          type = lib.types.bool;
        };
        file = lib.mkOption {
          type = lib.types.either lib.types.str lib.types.path;
          description = "Zone file resource records contain columns of data, separated by whitespace, that define the record.";
        };
        masters = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          description = "List of servers for inclusion in stub and secondary zones.";
        };
        slaves = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          description = "Addresses who may request zone transfers.";
          default = [ ];
        };
        allowQuery = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          description = ''
            List of address ranges allowed to query this zone. Instead of the address(es), this may instead
            contain the single string "any".
          '';
          default = [ "any" ];
        };
        extraConfig = lib.mkOption {
          type = lib.types.lines;
          description = "Extra zone config to be appended at the end of the zone section.";
          default = "";
        };
      };
    };

  # either:
  # * a zone with the regular zone options as in `services.bind.zones`
  # * a reference to a zone of another view
  bindViewZoneType =
    let
      reference =
        lib.types.addCheck
          (lib.types.submodule {
            # file shown as the declaration in the documentation
            _file = ./bind.nix;
            options.inView = lib.mkOption {
              type = lib.types.str;
              example = "internal";
              description = ''
                Name of the view that defines this zone (`in-view` option in BIND).
                The view referred to with `inView` needs a smaller `order`, and
                cannot itself be a reference.

                The options of the zone in the "target" view also apply to the clients of
                this view, so its `allowQuery` has to include them.
              '';
            };
          })
          # rejects an entry that also has zone options
          (entry: lib.isAttrs entry && lib.attrNames entry == [ "inView" ])
        // {
          description = "reference to a zone of another view, `inView` being the only option";
          descriptionClass = "noun";
        };
      zone =
        lib.types.addCheck
          (lib.types.submodule {
            # file shown as the declaration in the documentation
            _file = ./bind.nix;
            imports = [ bindZoneOptions ];
          })
          # rejects an entry with `inView`, so that the error when mixing options of both
          # subtypes will name both of them
          (entry: !(entry ? inView))
        // {
          description = "zone options";
          descriptionClass = "noun";
        };
    in
    lib.types.either zone reference
    // {
      # adds the zone options to the documentation, `either` omits them
      getSubOptions = prefix: zone.getSubOptions prefix // reference.getSubOptions prefix;
    };

  bindViewOptions = {
    options = {
      order = lib.mkOption {
        type = lib.types.int;
        default = 1000;
        description = ''
          Position of this view among the other views:
          * Views with a smaller value are tried first
          * Every view needs a different value
        '';
      };
      matchClients = lib.mkOption {
        type = lib.types.nonEmptyListOf lib.types.str;
        example = [
          "localhost"
          "192.168.1.0/24"
        ];
        description = ''
          Address match list for the source address of a query, `[ "any" ]` for
          all clients.
          Names of ACLs and TSIG keys (`key <name>`) are also accepted.
        '';
      };
      matchDestinations = lib.mkOption {
        type = lib.types.nonEmptyListOf lib.types.str;
        default = [ "any" ];
        example = [ "10.0.0.1" ];
        description = ''
          Address match list for the destination address of a query, for example
          the address of this server on one of its interfaces.
          A query has to match both this list and `matchClients`.
        '';
      };
      zones = lib.mkOption {
        type = lib.types.attrsOf bindViewZoneType;
        default = { };
        description = ''
          Zones served to the clients of this view.
          An entry is either a zone, or a reference to the zone of the same name
          in another view.
        '';
        example = {
          "example.com" = {
            master = true;
            file = "/var/dns/external/example.com";
          };
        };
      };
      extraConfig = lib.mkOption {
        type = lib.types.lines;
        default = "";
        example = "recursion no;";
        description = ''
          Extra lines to be added verbatim to the view section.
        '';
      };
    };
  };

  testRndcKey = pkgs.writeTextFile {
    name = "testrndc.key";
    text = ''
      key "rndc-key" {
        algorithm ${bindRndcMacType};
        secret "Ini0XSebb9LrYz7zprobBLZ2iwBEK5S9vh9zj/DozR8=";
      };
    '';
  };

  testFakeDir = "/tmp/test-fake-directory-for-named-checkconf";

  mkZone =
    {
      name,
      file,
      master ? true,
      slaves ? [ ],
      masters ? [ ],
      allowQuery ? [ ],
      extraConfig ? "",
    }:
    ''
      zone "${name}" {
        type ${if master then "master" else "slave"};
        file "${file}";
        ${
          if master then
            ''
              allow-transfer {
                ${lib.concatMapStrings (ip: "${ip};\n") slaves}
              };
            ''
          else
            ''
              masters {
                ${lib.concatMapStrings (ip: "${ip};\n") masters}
              };
            ''
        }
        allow-query { ${lib.concatMapStrings (ip: "${ip}; ") allowQuery}};
        ${extraConfig}
      };
    '';

  mkViewZone =
    name: zone:
    if zone ? inView then
      ''
        zone "${name}" { in-view "${zone.inView}"; };
      ''
    else
      mkZone zone;

  mkView = view: ''
    view "${view.name}" {
      match-clients { ${lib.concatMapStrings (entry: " ${entry}; ") view.matchClients} };
      match-destinations { ${lib.concatMapStrings (entry: " ${entry}; ") view.matchDestinations} };
      ${view.extraConfig}

      ${lib.concatStrings (lib.mapAttrsToList mkViewZone view.zones)}
    };
  '';

  sortedViews = lib.sortOn (view: view.order) (
    lib.mapAttrsToList (name: view: view // { inherit name; }) cfg.views
  );

  # the zones that have a file, without the references to them
  allZones =
    lib.attrValues cfg.zones
    ++ lib.filter (zone: !(zone ? inView)) (
      lib.concatMap (view: lib.attrValues view.zones) sortedViews
    );

  confFile = pkgs.writeTextFile {
    name = "named.conf";
    checkPhase = ''
      ${lib.optionalString cfg.checkConfig ''
        cp $target $TMPDIR/target_unpatched

        echo "Patching named configuration file...";
        ${cfg.preCheckConfig}

        echo "Checking named configuration file...";
        mkdir -p ${testFakeDir}
        if ! ${lib.getExe' bindPkg "named-checkconf"} -z $target; then
          cat -n $target
          echo
          echo "Check failed. Is your configuration using impure files?"
          echo
          echo "If your configuration is not checkable in sandbox, you can either:"
          echo "- Disable the check with 'services.bind.checkConfig = false', or"
          echo "- Patch your file for the check phase with 'services.bind.preCheckConfig'."
          exit 1
        fi

        mv $TMPDIR/target_unpatched $target
      ''}

      substituteInPlace $target \
        --replace-fail ${testRndcKey} ${bindRndcKeyFile} \
        --replace-fail ${testFakeDir} ${cfg.directory}
    '';

    # The include path in the first line will be replaced in the postCheck hook.
    text = ''
      include "${testRndcKey}";
      controls {
        inet 127.0.0.1 allow {localhost;} keys {"rndc-key";};
      };

      acl cachenetworks { ${lib.concatMapStrings (entry: " ${entry}; ") cfg.cacheNetworks} };
      acl badnetworks { ${lib.concatMapStrings (entry: " ${entry}; ") cfg.blockedNetworks} };

      options {
        listen-on port ${toString cfg.listenOnPort} { ${
          lib.concatMapStrings (entry: " ${entry}; ") cfg.listenOn
        } };
        listen-on-v6 port ${toString cfg.listenOnIpv6Port} { ${
          lib.concatMapStrings (entry: " ${entry}; ") cfg.listenOnIpv6
        } };
        allow-query-cache { cachenetworks; };
        blackhole { badnetworks; };
        forward ${cfg.forward};
        forwarders { ${lib.concatMapStrings (entry: " ${entry}; ") cfg.forwarders} };
        directory "${testFakeDir}";
        pid-file "/run/named/named.pid";
        ${cfg.extraOptions}
      };

      ${cfg.extraConfig}

      ${lib.concatMapStrings mkZone (lib.attrValues cfg.zones)}${lib.concatMapStrings mkView sortedViews}
    '';
  };
in

{

  ###### interface

  options = {

    services.bind = {

      enable = lib.mkEnableOption "BIND domain name server";

      package = lib.mkPackageOption pkgs "bind" { };

      cacheNetworks = lib.mkOption {
        default = [
          "127.0.0.0/24"
          "::1/128"
        ];
        type = lib.types.listOf lib.types.str;
        description = ''
          What networks are allowed to use us as a resolver.  Note
          that this is for recursive queries -- all networks are
          allowed to query zones configured with the `zones` option
          by default (although this may be overridden within each
          zone's configuration, via the `allowQuery` option).
          Zones in {option}`services.bind.views` are only visible to the clients
          of their view, and of the views that refer to them with `inView`.
          It is recommended that you limit cacheNetworks to avoid your
          server being used for DNS amplification attacks.
        '';
      };

      blockedNetworks = lib.mkOption {
        default = [ ];
        type = lib.types.listOf lib.types.str;
        description = ''
          What networks are just blocked.
        '';
      };

      ipv4Only = lib.mkOption {
        default = false;
        type = lib.types.bool;
        description = ''
          Only use ipv4, even if the host supports ipv6.
        '';
      };

      forwarders = lib.mkOption {
        default = config.networking.nameservers;
        defaultText = lib.literalExpression "config.networking.nameservers";
        type = lib.types.listOf lib.types.str;
        description = ''
          List of servers we should forward requests to.
        '';
      };

      forward = lib.mkOption {
        default = "first";
        type = lib.types.enum [
          "first"
          "only"
        ];
        description = ''
          Whether to forward 'first' (try forwarding but lookup directly if forwarding fails) or 'only'.
        '';
      };

      listenOn = lib.mkOption {
        default = [ "any" ];
        type = lib.types.listOf lib.types.str;
        description = ''
          Interfaces to listen on.
        '';
      };

      listenOnPort = lib.mkOption {
        default = 53;
        type = lib.types.port;
        description = ''
          Port to listen on.
        '';
      };

      listenOnIpv6 = lib.mkOption {
        default = [ "any" ];
        type = lib.types.listOf lib.types.str;
        description = ''
          Ipv6 interfaces to listen on.
        '';
      };

      listenOnIpv6Port = lib.mkOption {
        default = 53;
        type = lib.types.port;
        description = ''
          Ipv6 port to listen on.
        '';
      };

      directory = lib.mkOption {
        type = lib.types.str;
        default = "/run/named";
        description = "Working directory of BIND.";
      };

      zones = lib.mkOption {
        default = [ ];
        type =
          with lib.types;
          coercedTo (listOf attrs) bindZoneCoerce (attrsOf (lib.types.submodule bindZoneOptions));
        description = ''
          List of zones we claim authority over. With
          {option}`services.bind.views`, zones are set in the views instead.
        '';
        example = {
          "example.com" = {
            master = false;
            file = "/var/dns/example.com";
            masters = [ "192.168.0.1" ];
            slaves = [ ];
            extraConfig = "";
          };
        };
      };

      views = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule bindViewOptions);
        default = { };
        description = ''
          Views, which give different answers to different clients (split-horizon
          DNS). The first view that matches a query answers it, in the order
          given by the `order` option of the views.

          - With views, BIND requires every zone to be in a view, so
            {option}`services.bind.zones` has to be empty, and
            {option}`services.bind.extraConfig` cannot contain zones.
          - Queries that match no view are refused. This includes the queries of
            this host, unless a view matches its loopback addresses, for example
            with `localhost`.
          - Only clients in {option}`services.bind.cacheNetworks` can resolve names
            outside the zones. The default contains only the loopback addresses, so
            add the networks of the views to it.
          - Every view with recursion has its own cache, by default up to 90% of
            the physical memory.
            You might want to set the {option}`services.bind.extraOptions` to, e.g.:
            ```
              # for the views to share the cache
              attach-cache shared;
              # size of the cache, either shared or individual as per `attach-cache`
              max-cache-size 256m;
            ```
        '';
        example = lib.literalExpression ''
          {
            lan = {
              order = 10;
              matchClients = [
                "localhost"
                "192.168.1.0/24"
              ];
              zones."example.com" = {
                master = true;
                file = "/var/dns/lan/example.com";
              };
              zones."example.org" = {
                master = true;
                file = "/var/dns/example.org";
              };
            };
            vpn = {
              order = 20;
              matchClients = [ "100.64.0.0/10" ];
              zones."example.com" = {
                master = true;
                file = "/var/dns/vpn/example.com";
              };
              # the same zone as in the view `lan`
              zones."example.org".inView = "lan";
            };
          }
        '';
      };

      extraConfig = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = ''
          Extra lines to be added verbatim to the generated named configuration file.
        '';
      };

      extraOptions = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = ''
          Extra lines to be added verbatim to the options section of the
          generated named configuration file.
        '';
      };

      extraArgs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = ''
          Additional command-line arguments to pass to named.
        '';
        example = [
          "-n"
          "4"
        ];
      };

      configFile = lib.mkOption {
        type = lib.types.path;
        default = confFile;
        defaultText = lib.literalExpression "confFile";
        description = ''
          Overridable config file to use for named. By default, that
          generated by nixos. If overriden, it will not be checked by
          named-checkconf.
        '';
      };

      checkConfig = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Check configuration.

          The configuration will not be checked if you override the config file
          with `configFile`.
        '';
      };
      preCheckConfig = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = ''
          Run a script during the configuration check phase.

          This can be used to patch the configuration file if, for example, it
          contains elements not available in the sandbox.
          The configuration file is located in the variable `$target`.
        '';
        example = ''
          substituteInPlace $target \
            --replace-fail 'include "/secrets/domain.key"' ""
        '';
      };
    };

  };

  ###### implementation

  config = lib.mkIf cfg.enable {

    assertions = [
      {
        assertion = cfg.views == { } || cfg.zones == { };
        message = ''
          services.bind.zones cannot be used together with services.bind.views.
          Move these zones into a view: ${lib.concatStringsSep ", " (lib.attrNames cfg.zones)}
        '';
      }
      {
        assertion = lib.allUnique (map (view: view.order) sortedViews);
        message = ''
          The views in services.bind.views need different values of `order`, because
          the first matching view answers a query. Current values:
          ${lib.concatMapStringsSep ", " (view: "${view.name} = ${toString view.order}") sortedViews}
        '';
      }
    ];

    networking.resolvconf.useLocalResolver = lib.mkDefault true;

    users.users.${bindUser} = {
      group = bindUser;
      description = "BIND daemon user";
      isSystemUser = true;
    };
    users.groups.${bindUser} = { };

    systemd.tmpfiles.settings."bind" = lib.mkIf (cfg.directory != "/run/named") {
      ${cfg.directory} = {
        d = {
          user = bindUser;
          group = bindUser;
          age = "-";
        };
      };
    };
    systemd.services.bind = {
      description = "BIND Domain Name Server";
      after = [ "network.target" ];
      wantedBy = [ "multi-user.target" ];

      preStart = ''
        if ! [ -f ${bindRndcKeyFile} ]; then
          ${lib.getExe' bindPkg "rndc-confgen"} -c ${bindRndcKeyFile} -a -A ${bindRndcMacType} 2>/dev/null
        fi
      '';

      serviceConfig = {
        Restart = "always";
        Type = "notify-reload";
        ExecStart = "${bindNamedExe} -f ${lib.optionalString cfg.ipv4Only "-4"} -c ${cfg.configFile} ${lib.concatStringsSep " " cfg.extraArgs}";
        User = bindUser;
        RuntimeDirectory = "named";
        RuntimeDirectoryPreserve = "yes";
        ConfigurationDirectory = "bind";
        ReadWritePaths = [
          (map (zone: if (lib.hasPrefix "/" zone.file) then "-${dirOf zone.file}" else "") allZones)
          cfg.directory
        ];
        CapabilityBoundingSet = "CAP_NET_BIND_SERVICE";
        AmbientCapabilities = "CAP_NET_BIND_SERVICE";
        # Security
        NoNewPrivileges = true;
        # Sandboxing
        ProtectSystem = "strict";
        ReadOnlyPaths = "/sys";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        PrivateMounts = true;
        ProtectHostname = true;
        ProtectClock = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectProc = "invisible";
        ProcSubset = "pid";
        RemoveIPC = true;
        RestrictAddressFamilies = [ "AF_UNIX AF_INET AF_INET6 AF_NETLINK" ];
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        RestrictNamespaces = true;
        # System Call Filtering
        SystemCallArchitectures = "native";
        SystemCallFilter = "~@mount @debug @clock @reboot @resources @privileged @obsolete acct modify_ldt add_key adjtimex clock_adjtime delete_module fanotify_init finit_module get_mempolicy init_module io_destroy io_getevents iopl ioperm io_setup io_submit io_cancel kcmp kexec_load keyctl lookup_dcookie migrate_pages move_pages open_by_handle_at perf_event_open process_vm_readv process_vm_writev ptrace remap_file_pages request_key set_mempolicy swapoff swapon uselib vmsplice";
      };

      unitConfig.Documentation = "man:named(8)";
    };
  };
}
