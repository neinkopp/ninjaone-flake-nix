{
  description = "NinjaOne agent from local .deb for NixOS";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-24.05";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f (import nixpkgs { inherit system; }));
    in
    {
      lib.mkNinjaFromDeb =
        {
          pkgs,
          debPath,
          pname ? "ninjaone-agent",
          version ? "local",
        }:
        pkgs.stdenvNoCC.mkDerivation {
          inherit pname version;
          src = debPath;

          nativeBuildInputs = [
            pkgs.dpkg
            pkgs.autoPatchelfHook
          ];

          buildInputs = with pkgs; [
            glibc
            gcc.lib
            mesa
            libglvnd
            xorg.libxcb
            xorg.libX11
            xorg.libXext
            libxkbcommon
          ];

          unpackPhase = ''
            runHook preUnpack
            mkdir -p deb
            dpkg-deb -x "$src" deb
            runHook postUnpack
          '';

          installPhase = ''
            runHook preInstall
            mkdir -p "$out"
            cp -R deb/* "$out"/

            # Create a convenience symlink to the agent binary
            mkdir -p "$out/bin"
            AGENT_BIN="$out/opt/NinjaRMMAgent/programfiles/ninjarmm-linagent"
            if [ -x "$AGENT_BIN" ]; then
              ln -s "$AGENT_BIN" "$out/bin/ninjaone-agent"
              echo "Agent binary: $AGENT_BIN"
            else
              echo "WARNING: expected agent binary not found at $AGENT_BIN"
            fi

            # Normalize systemd units into canonical path (if deb ships them)
            if [ -d "$out/lib/systemd/system" ]; then
              true
            elif [ -d "$out/etc/systemd/system" ]; then
              mkdir -p "$out/lib/systemd/system"
              cp -R "$out/etc/systemd/system/"* "$out/lib/systemd/system/" || true
            fi

            runHook postInstall
          '';

          meta = with pkgs.lib; {
            description = "NinjaOne agent packaged from a local .deb";
            homepage = "https://www.ninjaone.com/";
            license = licenses.unfreeRedistributable;
            platforms = platforms.linux;
          };
        };

      nixosModules.ninjaone =
        {
          lib,
          pkgs,
          config,
          ...
        }:
        let
          cfg = config.services.ninjaone;

          ninjaPkg =
            if cfg.package != null then
              cfg.package
            else if cfg.debPath != null then
              self.lib.mkNinjaFromDeb {
                inherit pkgs;
                debPath = cfg.debPath;
                pname = "ninjaone-agent";
              }
            else
              null;

          hasUpstreamUnits = ninjaPkg != null && lib.pathExists "${ninjaPkg}/lib/systemd/system";

          # Choose ExecStart: prefer the convenience symlink; otherwise the explicit relative path
          execStart =
            if ninjaPkg == null then
              (throw "services.ninjaone: no package or debPath provided.")
            else if lib.pathExists "${ninjaPkg}/bin/ninjaone-agent" then
              "${ninjaPkg}/bin/ninjaone-agent"
            else if cfg.agentBinaryRelativePath != null then
              "${ninjaPkg}/${cfg.agentBinaryRelativePath}"
            else
              (throw ''
                services.ninjaone: agent binary not found. Set services.ninjaone.agentBinaryRelativePath,
                e.g. "opt/NinjaRMMAgent/programfiles/ninjarmm-linagent".
              '');
        in
        {
          options.services.ninjaone = with lib; {
            enable = mkEnableOption "NinjaOne agent";

            debPath = mkOption {
              type = with types; nullOr path;
              default = null;
              example = "/home/you/Downloads/ninja-agent_amd64.deb";
              description = "Absolute path to the local NinjaOne .deb file.";
            };

            package = mkOption {
              type = with types; nullOr package;
              default = null;
              description = "Provide a prebuilt package instead of debPath.";
            };

            useUpstreamUnits = mkOption {
              type = types.bool;
              default = true;
              description = "Use systemd units shipped in the .deb if available.";
            };

            serviceName = mkOption {
              type = types.str;
              default = "ninjaone-agent";
              description = "Name of the fallback systemd service (when not using upstream units).";
            };

            agentBinaryRelativePath = mkOption {
              type = with types; nullOr str;
              # from your tree:
              default = "opt/NinjaRMMAgent/programfiles/ninjarmm-linagent";
              example = "opt/NinjaRMMAgent/programfiles/ninjarmm-linagent";
              description = "Relative path inside the package to the agent binary.";
            };

            extraEnv = mkOption {
              type = types.attrsOf types.str;
              default = { };
              description = "Extra environment variables for the fallback unit.";
            };
          };

          config = lib.mkIf cfg.enable (
            lib.mkMerge [
              {
                assertions = [
                  {
                    assertion = ninjaPkg != null;
                    message = "services.ninjaone.enable = true, but neither debPath nor package is set.";
                  }
                ];
              }

              {
                environment.systemPackages = [ ninjaPkg ];
                nixpkgs.config.allowUnfree = true;
              }

              (lib.mkIf (cfg.useUpstreamUnits && hasUpstreamUnits) {
                systemd.packages = [ ninjaPkg ];
              })

              (lib.mkIf (cfg.useUpstreamUnits == false || (!hasUpstreamUnits)) {
                systemd.services.${cfg.serviceName} = {
                  description = "NinjaOne Agent";
                  wantedBy = [ "multi-user.target" ];
                  after = [ "network-online.target" ];
                  wants = [ "network-online.target" ];
                  serviceConfig = {
                    ExecStart = execStart;
                    Restart = "always";
                    DynamicUser = true;
                    StateDirectory = "ninjaone";
                    WorkingDirectory = "/var/lib/ninjaone";
                  };
                  environment = cfg.extraEnv;
                };
              })
            ]
          );
        };

      packages = forAllSystems (pkgs: {
        default = pkgs.writeText "README" ''
          Use the NixOS module: services.ninjaone.{enable,debPath}.
        '';
      });
    };
}
