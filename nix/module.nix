{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.taina;
  container = config.services.beam.containers.taina;
  inherit
    (lib)
    mkIf
    mkOption
    mkEnableOption
    types
    concatStringsSep
    mapAttrsToList
    escapeShellArg
    ;

  confLines =
    [
      "url_scheme = ${cfg.scheme}"
      "hostname = ${cfg.hostname}"
      "url_port = ${toString cfg.urlPort}"
      "bind_ip = 0.0.0.0"
      "port = ${toString container.port}"
      "max_blob_size = ${toString cfg.maxBlobSize}"
      "max_concurrent_uploads = ${toString cfg.maxConcurrentUploads}"
      "data_dir = /data"
      "storage_dir = /app/storage"
      "backup_dir = /app/backups"
      "backup_enabled = ${lib.boolToString cfg.backup.enable}"
      "backup_schedule = ${cfg.backup.schedule}"
      "backup_keep_last = ${toString cfg.backup.keepLast}"
      "backup_max_age_days = ${toString cfg.backup.maxAgeDays}"
      "update_check = ${lib.boolToString cfg.updateCheck}"
    ]
    ++ mapAttrsToList (key: value: "${key} = ${value}") cfg.settings;

  confFile = pkgs.writeText "taina.conf" (concatStringsSep "\n" confLines + "\n");

  deploymentKeys = [
    "url_scheme"
    "hostname"
    "url_port"
    "bind_ip"
    "port"
    "max_blob_size"
    "max_concurrent_uploads"
    "data_dir"
    "storage_dir"
    "backup_dir"
    "backup_enabled"
    "backup_schedule"
    "backup_keep_last"
    "backup_max_age_days"
    "update_check"
  ];
  collisions = builtins.filter (key: builtins.hasAttr key cfg.settings) deploymentKeys;
  userSpec = "${toString container.uid}:${toString container.gid}";
  storageChecks = concatStringsSep "\n" (map (path: "  require_mount ${escapeShellArg (toString path)}") container.requiredMounts);

  operator = pkgs.writeShellApplication {
    name = "taina";
    runtimeInputs = [config.virtualisation.docker.package config.systemd.package pkgs.util-linux];
    text =
      lib.replaceStrings
      ["@IMAGE@" "@CONTAINER@" "@SERVICE@" "@DATA_DIR@" "@STORAGE_DIR@" "@CONFIG_FILE@" "@BACKUP_DIR@" "@USER_SPEC@" "@STORAGE_CHECKS@"]
      [
        (escapeShellArg container.image)
        (escapeShellArg "taina")
        (escapeShellArg "taina")
        (escapeShellArg container.dataDir)
        (escapeShellArg cfg.storageDir)
        (escapeShellArg confFile)
        (escapeShellArg cfg.backupDir)
        (escapeShellArg userSpec)
        storageChecks
      ]
      (builtins.readFile ./operator.sh);
  };
in {
  options.services.taina = {
    hostname = mkOption {
      type = types.str;
      example = "community.example.org";
    };
    scheme = mkOption {
      type = types.enum ["http" "https"];
      default = "https";
    };
    urlPort = mkOption {
      type = types.port;
      default =
        if cfg.scheme == "http"
        then 80
        else 443;
    };
    maxBlobSize = mkOption {
      type = types.int;
      default = 2 * 1024 * 1024 * 1024;
      example = 100 * 1024 * 1024;
      description = "Maximum size of one uploaded file, in bytes.";
    };
    maxConcurrentUploads = mkOption {
      type = types.int;
      default = 10;
    };
    storageDir = mkOption {
      type = types.path;
      default = "/var/lib/taina-storage";
    };
    backupDir = mkOption {
      type = types.path;
      default = "/var/lib/taina-backups";
    };
    backup = {
      enable = mkEnableOption "scheduled backups";
      schedule = mkOption {
        type = types.str;
        default = "0 4 * * *";
        example = "0 */6 * * *";
        description = "UTC cron schedule for automatic backups.";
      };
      keepLast = mkOption {
        type = types.int;
        default = 7;
        description = "Maximum number of backup archives to retain after automatic backups (0 = unlimited).";
      };
      maxAgeDays = mkOption {
        type = types.int;
        default = 0;
        description = "Maximum age in days for retained backup archives after automatic backups (0 = disabled).";
      };
    };
    updateCheck = mkOption {
      type = types.bool;
      default = false;
    };
    settings = mkOption {
      type = types.attrsOf types.str;
      default = {};
      description = "Uncommon taina.conf keys. Module-owned keys are rejected.";
    };
  };

  config = lib.mkMerge [
    {
      services.beam.containers.taina = {
        entrypoint = "/app/bin/server";
        cmd = [];
        environment.TAINA_CONFIG = "/data/taina.conf";
        volumes = [
          "${cfg.storageDir}:/app/storage"
          "${cfg.backupDir}:/app/backups"
          "${confFile}:/data/taina.conf:ro"
        ];
      };
    }
    (mkIf container.enable {
      assertions = [
        {
          assertion = container.port != null;
          message = "services.beam.containers.taina.port must be set.";
        }
        {
          assertion = collisions == [];
          message = "services.taina.settings must not set module-owned keys: ${concatStringsSep ", " collisions}.";
        }
        {
          assertion = cfg.maxBlobSize > 0;
          message = "services.taina.maxBlobSize must be positive.";
        }
        {
          assertion = cfg.maxConcurrentUploads > 0;
          message = "services.taina.maxConcurrentUploads must be positive.";
        }
        {
          assertion = cfg.backup.keepLast >= 0;
          message = "services.taina.backup.keepLast must be non-negative.";
        }
        {
          assertion = cfg.backup.maxAgeDays >= 0;
          message = "services.taina.backup.maxAgeDays must be non-negative.";
        }
      ];

      systemd.tmpfiles.rules = [
        "d '${cfg.storageDir}' 0750 taina taina -"
        "d '${cfg.backupDir}' 0750 taina taina -"
      ];

      environment.systemPackages = [operator];
    })
  ];
}
