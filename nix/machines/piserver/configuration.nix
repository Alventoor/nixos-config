
  { config, pkgs, lib, ... }:

  let
    user = "alventoor";

    interface = "eth0";
    hostname = "piserver";
    ipv4_network = "192.168.1.0";
    ipv4_address = "192.168.1.202";
    ipv4_gateway = "192.168.1.254";
    ipv6_network = "2a01:e0a:a9e:1000::";
    ipv6_address = "2a01:e0a:a9e:1000:fcf8:a089:fa3c:2582";

    unbound_roothints = "${config.system.persistentDirectory}/etc/unbound/root.hints";

    domain_name = "jl-mc.duckdns.org";

    gitea_port = "3000";
    gitea_domain_name = "gitea.${domain_name}";

    vaultwarden_port = "8812";
    vaultwarden_domain_name = "vaultwarden.${domain_name}";

    flatpak_repo_domain_name = "flatpak.${domain_name}";
    flatpak_repo_user = "flatpak";
    flatpak_repo_directory = "/srv/flatpak-repo";

  in {
    imports = [
      ../../modules/base.nix
      ../../modules/sshd.nix
      ./hardware-configuration.nix
      ./das-configuration.nix
    ];

    _module.args.piSystem = {
      ipv4Network = ipv4_network;
      ipv6Network = ipv6_network;

      flatpakRepository.directory = flatpak_repo_directory;
    };

    # Configuration des secrets
    sops = {
      defaultSopsFile = ./secrets.yaml;
      age.sshKeyPaths = [ "${config.system.persistentDirectory}/etc/ssh/ssh_host_ed25519_key" ];

      secrets.duckdns_credentials = {};
      secrets.vaultwarden_env = {};
      secrets.alventoor_password.neededForUsers = true;
    };

    system = {
      # Active la mise à jour automatique du système
      autoUpgrade = {
        enable = true;
        allowReboot = true;

        flake = "path:/etc/nixos";
        flags = [ "--update-input" "nixpkgs" "--update-input" "sops-nix" "--update-input" "nixos-raspberrypi" ];
        dates = "*-*-15,28 03:30:00";
      };

      stateVersion = "22.05";
    };

    nix = {
      # Réduit l'espace disque utilisé par le store
      settings.auto-optimise-store = true;

      # Nettoie les anciens paquets après chaque upgrade
      gc = {
        automatic = true;
        dates = "*-*-15,28 05:30:00";
        options = "--delete-older-than 30d";
      };
    };

    # Augmente la taille du buffer des requêtes UDP
    # Cela évite de perdre des messages lors des pics de trafic
    boot.kernel.sysctl = {
      "net.core.rmem_max" = 4194304;
      "net.core.wmem_max" = 4194304;
    };

    networking = {
      hostName = hostname;

      dhcpcd.enable = false;

      firewall = {
        # Autorise les connexions entrantes vers les divers services hébergés.
        # (DNS, site web)
        allowedUDPPorts = [ 53 80 443 ];
        allowedTCPPorts = [ 53 80 443 ];
      };

      interfaces."${interface}" = {
        # Assigne une adresse ipv4 statique
        useDHCP = false;  
        ipv4.addresses = [
          {
            address = ipv4_address;
            prefixLength = 24;
          }
        ];

        # Assigne une adresse ipv6 statique
        ipv6.addresses = [
          {
            address = ipv6_address;
            prefixLength = 64;
          }
        ];
      };

      defaultGateway = {
        address = ipv4_gateway;
        interface = interface;
      };
      nameservers = [ "127.0.0.1" "::1" ];
    };

    users = {
      mutableUsers = false;

      # Désactive l'utilisateur root
      users.root.hashedPassword = "*";

      groups = {
        ${user} = {};
        ${flatpak_repo_user} = {};
      };

      users = {
        ${user} = {
          isNormalUser = true;
          hashedPasswordFile = config.sops.secrets.alventoor_password.path;
          group = user;
          extraGroups = [ "wheel" ];
        };

        ${flatpak_repo_user} = {
          isSystemUser = true;
          useDefaultShell = true;
          group = flatpak_repo_user;

          openssh.authorizedKeys.keys = [
            ''command="${pkgs.rrsync}/bin/rrsync ${flatpak_repo_directory}",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIP2e3OhwVayw7SPo0ISqNdb4kzM+SO0/ALrVjMm3+NXl''
          ];
        };
      };
    };

    # Configuration du serveur DNS
    services.unbound = {
      enable = true;
      settings = {
        server = {
          verbosity = 1;
          use-syslog = true;

          interface = [ ipv4_address ipv6_address "127.0.0.1" "::1" ];
          port = 53;

          # Liste les ordinateurs autorisés à effectuer des requêtes DNS
          access-control = [
            "127.0.0.1 allow"
            "::1 allow"
            "${ipv4_network}/24 allow"
            "${ipv6_network}/64 allow"
          ];
          do-ip4 = true;
          do-ip6 = true;
          do-udp = true;
          do-tcp = true;

          hide-identity = true;
          hide-version = true;
          harden-glue = true;
          harden-dnssec-stripped = true;
          use-caps-for-id = true;

          unwanted-reply-threshold = 10000;

          # Paramètres de performance
          num-threads = 4;
          msg-cache-slabs = 8;
          rrset-cache-slabs = 8;
          infra-cache-slabs = 8;
          key-cache-slabs = 8;
          rrset-cache-size = "100m";
          msg-cache-size = "50m";

          prefetch = true;

          # Empêche de renvoyer en réponse les adresses du réseau privé
          private-address = [
            "10.0.0.0/8"
            "172.16.0.0/12"
            "192.168.0.0/16"
            "169.254.0.0/16"
            "fd00::/8"
            "fe80::/10"
          ];

          # Autorise ce domaine à contenir des adresses du réseau privé
          private-domain = "lan";

          local-zone = "lan. static";
          local-data = [
            "\"raspberry.lan. IN A ${ipv4_address}\""
            "\"raspberry.lan. IN AAAA ${ipv6_address}\""
          ];
          local-data-ptr = [
            "\"${ipv4_address} raspberry.lan\""
            "\"${ipv6_address} raspberry.lan\""
          ];

          # Emplacement du fichier contenant les infos sur les serveurs DNS roots
          root-hints = unbound_roothints;
        };
      };
    };

    # Service chargé de mettre automatiquement à jour root.hints
    systemd.services.update-roothints = {
      description = "Update root.hints file for Unbound";
      after = [ "network.target" ];

      serviceConfig = {
        Type = "oneshot";
        Restart = "on-failure";
        RestartSec = "30m";
        RestartSteps = 4;
        RestartMaxDelaySec = "1d";
      };

      path = [ pkgs.curl ];
      script = ''
        curl -o ${unbound_roothints} https://www.internic.net/domain/named.cache
        systemctl restart unbound
      '';
    };

    # Timeur chargé d'exécuter tous les mois le service au-dessus
    systemd.timers.update-roothints = {
      description = "Update Unbound root.hints file every six months";
      wantedBy = [ "timers.target" ];
      partOf = [ "update-roothints.service" ];
      timerConfig = { 
        OnCalendar = "*-01,07-01 03:30:00";
        Unit = "update-roothints.service";
      };
    };

    # Service chargé de relever la température du processeur toutes les heures
    systemd.services.temp-monitoring = {
      description = "Log the CPU temperature";
      serviceConfig.Type = "oneshot";
      path = [ pkgs.libraspberrypi ];
      script = "vcgencmd measure_temp";
    };

    systemd.timers.temp-monitoring = {
      description = "Log the CPU temperature every 30 minutes";
      wantedBy = [ "timers.target" ];
      partOf = [ "temp-monitoring.service" ];
      timerConfig = {
        OnCalendar = "*-*-* *:00/30:00";
        Unit = "temp-monitoring.service";
      };
    };

    services = {
      # Mise en place du service Vaultwarden
      vaultwarden = {
        enable = true;

        config = {
          SIGNUPS_ALLOWED = false;

          # On change le port par défaut pour éviter des conflits
          ROCKET_PORT = vaultwarden_port;
          ROCKET_LOG = "critical";

          DOMAIN = "https://${vaultwarden_domain_name}";
        };

        environmentFile = config.sops.secrets.vaultwarden_env.path;
      };

      gitea = {
        enable = true;

        settings = {
          service.DISABLE_REGISTRATION = true;
          server.ROOT_URL = "https://${gitea_domain_name}";
        };
      };
    };

    # Génération des certificats de sécurités pour le nom de domaine
    security.acme = {
      acceptTerms = true;

      defaults = {
        email = "julienm99@tutamail.com";

        dnsProvider = "duckdns";
        webroot = null;
        environmentFile = config.sops.secrets.duckdns_credentials.path;
      };
    };

    # Mise en place d'un reverse proxy chargé de rediriger les connexions entrantes
    # ver le serveur web
    services.nginx = {
      enable = true;

      recommendedGzipSettings = true;
      recommendedOptimisation = true;
      recommendedProxySettings = true;
      recommendedTlsSettings = true;

      virtualHosts = {
        # Empêche d'accéder au site web depuis les adresses non désirées
        "${domain_name}" = {
          default = true;

          forceSSL = true;
          enableACME = true;

          # Disable HTTP-01 challenge
          acmeRoot = null;

          locations."/".return = "403";
        };

        # Redirige les utilisateurs vers le service vaultwarden
        "${vaultwarden_domain_name}" = {
          forceSSL = true;
          enableACME = true;

          # Disable HTTP-01 challenge
          acmeRoot = null;

          locations."/" = {
            # In 1.37, Vaultwarden still only listen on IPv4 connections
            # So we specify directly the IPv4 loopback address instead of localhost
            proxyPass = "http://127.0.0.1:${vaultwarden_port}";
            proxyWebsockets = true;
          };
        };

        # Redirige les utilisateurs vers le service gitea
        "${gitea_domain_name}" = {
          forceSSL = true;
          enableACME = true;

          # Disable HTTP-01 challenge
          acmeRoot = null;

          locations."/" = {
            proxyPass = "http://localhost:${gitea_port}";
            extraConfig = "client_max_body_size 0;";
          };
        };

        "${flatpak_repo_domain_name}" = {
          forceSSL = true;
          enableACME = true;

          # Disable HTTP-01 challenge
          acmeRoot = null;

          locations."/".root = flatpak_repo_directory;
        };
      };
    };

    # Protection fail2ban pour les services auto-hébergés
    services.fail2ban = {
      enable = true;

      jails = {
        vaultwarden = ''
          enabled = true
          port = 80,443
          filter = vaultwarden
          journalmatch = _SYSTEMD_UNIT=vaultwarden.service + _COMM=vaultwarden
        '';

        vaultwarden-admin = ''
          enabled = true
          port = 80,443
          filter = vaultwarden-admin
          journalmatch = _SYSTEMD_UNIT=vaultwarden.service + _COMM=vaultwarden
        '';

        gitea = ''
          enabled = true
          port = 80,443
          filter = gitea
          journalmatch = _SYSTEMD_UNIT=gitea.service + _COMM=gitea
        '';
      };
    };

    environment.etc = {
      # Filtres fail2ban pour le service vaultwarden
      "fail2ban/filter.d/vaultwarden.local" = {
        text = ''
          [INCLUDES]
          before = common.conf

          [Definition]
          failregex = ^.*Username or password is incorrect\. Try again\. IP: <ADDR>\. Username:.*$
          ignoreregex =
        '';
      };

      "fail2ban/filter.d/vaultwarden-admin.local" = {
        text = ''
          [INCLUDES]
          before = common.conf

          [Definition]
          failregex = ^.*Invalid admin token\. IP: <ADDR>.*$
          ignoreregex =
        '';
      };

      "fail2ban/filter.d/gitea.local" = {
        text = ''
          [INCLUDES]
          before = common.conf

          [Definition]
          failregex =  .*(Failed authentication attempt|invalid credentials|Attempted access of unknown user).* from <HOST>
          ignoreregex =
        '';
      };
    };

    # Installation manuelle des paquets
    environment.systemPackages = with pkgs; [
      libraspberrypi
      raspberrypi-eeprom
      cryptsetup
    ];

    programs.git = {
      enable = true;
      package = pkgs.gitMinimal;
    };
  }
