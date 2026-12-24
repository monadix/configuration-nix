{ config, lib, pkgs, inputs, ... }:
let
  cfg = config.programs.pi-coding-agent;
  json = pkgs.formats.json { };
  agentDir = "${config.home.homeDirectory}/.pi/agent";
  # pi-ai 1.5 declares @earendil-works/pi-schema, but the nixpkgs build of
  # pi-coding-agent omits it. Async subagents resolve their host peers from this
  # tree and refuse to launch without it, so install it next to pi-ai.
  piSchema = pkgs.runCommand "pi-schema-${pkgs.pi-coding-agent.version}" { } ''
    mkdir -p $out/lib/node_modules/@earendil-works/pi-schema
    tar --strip-components=1 -xzf ${pkgs.fetchurl {
      url = "https://registry.npmjs.org/@earendil-works/pi-schema/-/pi-schema-1.5.0.tgz";
      hash = "sha256-hh923YROkLalBn3C2Cop/THDLN6PPLAwzYGZ7ZQGt48=";
    }} -C $out/lib/node_modules/@earendil-works/pi-schema
  '';
  piPackage = pkgs.pi-coding-agent.overrideAttrs (old: {
    postInstall = (old.postInstall or "") + ''
      install -d $out/lib/node_modules/pi-monorepo/node_modules/@earendil-works
      cp -r ${piSchema}/lib/node_modules/@earendil-works/pi-schema \
        $out/lib/node_modules/pi-monorepo/node_modules/@earendil-works/
    '';
  });
  extensions = import ./extensions/_bundle.nix { inherit pkgs inputs; pi = piPackage; };
  extensionNames = builtins.attrNames (import ./extensions/_pins.nix).deps;
  settings = json.generate "pi-settings-defaults.json" {
    theme = "dark";
    defaultProvider = "opencode-go";
    defaultModel = "deepseek-v4.1-flash";
    defaultThinkingLevel = "high";
    defaultTools = [ "+codemode" ];
    retry = {
      enabled = true;
      maxRetries = 20;
      baseDelayMs = 5000;
      maxAgentDelayMs = 60000;
    };
    npmCommand = [ "${pkgs.nodejs}/bin/npm" ];
    packages = map (name: "${extensions}/lib/pi-extensions/node_modules/${name}") extensionNames;
  };
  secretCommand = cat: name:
    "!${cat} ${lib.escapeShellArg config.sops.secrets.${name}.path}";
  # CPA accepts only allowlisted command names, not paths.
  cpaSecretCommand = secretCommand "cat";
  credentials = json.generate "pi-credential-defaults.json" {
    deepseekApiKey = secretCommand "${pkgs.coreutils}/bin/cat" "deepseek-api-key";
    opencodeGoApiKey = secretCommand "${pkgs.coreutils}/bin/cat" "opencode-api-key";
    exaApiKey = secretCommand "${pkgs.coreutils}/bin/cat" "exa-api-key";
  };
  blackhole = json.generate "pi-blackhole-config.json" {
    compaction = "auto";
    compactionEngine = "blackhole";
    model = {
      provider = "deepseek";
      id = "deepseek-flash";
      thinking = "off";
      cooldownHours = 6;
    };
    observerModel = {
      provider = "opencode-go";
      id = "hy4-flash";
      thinking = "high";
      cooldownHours = 12;
      cooldownMinutesTransient = 5;
    };
    observerFallbackModels = [
      {
        provider = "opencode-go";
        id = "gpt-6-luna";
        thinking = "low";
        cooldownHours = 6;
      }
    ];
    reflectorModel = {
      provider = "opencode-go";
      id = "hy4-flash";
      thinking = "high";
      cooldownHours = 12;
      cooldownMinutesTransient = 5;
    };
    reflectorFallbackModels = [
      {
        provider = "opencode-go";
        id = "mimo-v2.6-flash";
        thinking = "low";
        cooldownHours = 6;
      }
    ];
    dropperModel = {
      provider = "opencode-go";
      id = "hy4-flash";
      thinking = "high";
      cooldownHours = 12;
      cooldownMinutesTransient = 5;
    };
    dropperFallbackModels = [
      {
        provider = "opencode-go";
        id = "qwen3.8-flash";
        thinking = "off";
        cooldownHours = 6;
      }
    ];
  };
in
{
  options.programs.pi-coding-agent.cpaApiKeySecret = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "pi-cpa-api-key";
    description = "Optional key in the SOPS secrets file containing the CPA API key.";
  };

  config = {
    programs.pi-coding-agent = {
      enable = true;
      package = piPackage;
      cpaApiKeySecret = "pi-cpa-api-key";
      extraPackages = [ pkgs.nodejs ];
      context = ../AGENTS.md;
      # settings.json stays writable for /settings, /model and pi install.
    };

    sops.secrets = {
      context7-api-key = { };
      deepseek-api-key = { };
      opencode-api-key = { };
      exa-api-key = { };
      internal-cpa-url = { };
    } // lib.optionalAttrs (cfg.cpaApiKeySecret != null) {
      ${cfg.cpaApiKeySecret} = { };
    };

    home.file = (import ./_subagents.nix) // {
      ".pi/agent/extensions/opencode-live.ts".source = ./extensions/opencode-live.ts;
      ".pi/agent/extensions/list-models.ts".source = ./extensions/list-models.ts;
      ".pi/agent/mcp.json".text = builtins.toJSON {
        mcpServers.context7 = {
          url = "https://mcp.context7.com/mcp";
          description = "Look up current library and framework documentation.";
          exposure = "direct";
          headers.CONTEXT7_API_KEY =
            "!${pkgs.coreutils}/bin/cat ${lib.escapeShellArg config.sops.secrets.context7-api-key.path}";
        };
      };
      ".pi/agent/pi-cliproxyapi-provider/config.json".source =
        config.lib.file.mkOutOfStoreSymlink config.sops.templates."pi-cliproxyapi-provider.json".path;
      ".pi/agent/pi-blackhole/pi-blackhole-config.json".source = blackhole;
    };

    sops.templates."pi-cliproxyapi-provider.json".content = builtins.toJSON ({
      providerName = "cpa";
      baseUrl = config.sops.placeholder.internal-cpa-url;
      authRequired = true;
      authHeader = true;
    } // lib.optionalAttrs (cfg.cpaApiKeySecret != null) {
      apiKey = cpaSecretCommand cfg.cpaApiKeySecret;
    });

    # Reapply declared defaults, preserving other runtime settings and packages.
    # Remove retired permission/reviewer packages and merge CPA context overrides.
    home.activation.piSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run ${pkgs.python3}/bin/python3 ${./merge-settings.py} \
        ${lib.escapeShellArg agentDir} ${settings} ${credentials}
    '';
  };
}
