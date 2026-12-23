{
  lib,
  pkgs,
  pkgs-unstable,
  ...
}:

let
  llm = import ../shared/llm.nix;

  # Claude Code tegen het lokale model, zonder je normale `claude` te raken.
  # Alle modelniveaus naar hetzelfde model, anders wisselt de server steeds.
  # Ander model: CLAUDE_LOCAL_MODEL=qwen3.5-9b claude-local
  claude-local = pkgs.writeShellScriptBin "claude-local" ''
    model="''${CLAUDE_LOCAL_MODEL:-${llm.defaultModel}}"
    export ANTHROPIC_BASE_URL=${llm.baseUrl}
    ANTHROPIC_AUTH_TOKEN="$(cat ${llm.apiKeyFile})" || exit 1
    export ANTHROPIC_AUTH_TOKEN
    export ANTHROPIC_API_KEY=""
    export ANTHROPIC_MODEL="$model"
    export ANTHROPIC_DEFAULT_OPUS_MODEL="$model"
    export ANTHROPIC_DEFAULT_SONNET_MODEL="$model"
    export ANTHROPIC_DEFAULT_HAIKU_MODEL="$model"
    export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
    exec ${lib.getExe pkgs-unstable.claude-code} "$@"
  '';

  # Haalt de GGUF's uit shared/llm.nix op naar /srv/models (slaat bestaande over).
  # Eerste deel van `file` is de eigen map, de rest het pad in de repo.
  llm-download = pkgs.writeShellScriptBin "llm-download" ''
    set -euo pipefail
    ${lib.concatMapStringsSep "\n" (
      m:
      let
        parts = lib.splitString "/" m.file;
        localDir = builtins.head parts;
        repoPath = lib.concatStringsSep "/" (builtins.tail parts);
        what =
          if m ? include then
            lib.concatMapStringsSep " " (p: "--include ${lib.escapeShellArg p}") m.include
          else
            lib.escapeShellArg repoPath;
      in
      ''
        echo "==> ${m.repo} ${if m ? include then toString m.include else repoPath}"
        ${pkgs.python3Packages.huggingface-hub}/bin/hf download ${m.repo} ${what} \
          --local-dir ${llm.modelDir}/${localDir}
      ''
    ) (lib.attrValues llm.models)}
  '';
in
{
  # Ollama alleen nog voor de cloudmodellen (*:cloud); lokale modellen draaien
  # via llama-server (modules/nixos/ai.nix). Daarom geen CUDA-build meer.
  services.ollama = {
    enable = true;
    package = pkgs-unstable.ollama;
  };

  programs.opencode = {
    enable = true;
    settings = {
      model = "llamacpp/${llm.defaultModel}";
      # Bewust geen small_model: dan maakt OpenCode de sessietitels met het
      # gekozen model. Een vast klein model laat de server wisselen zodra je
      # een ander model dan het standaardmodel kiest.
      enabled_providers = [ "llamacpp" ];
      autoupdate = false;
      share = "disabled";
      provider.llamacpp = {
        npm = "@ai-sdk/openai-compatible";
        name = "llama.cpp (lokaal)";
        options = {
          baseURL = "${llm.baseUrl}/v1";
          # OpenCode leest de sleutel bij het starten uit het bestand
          apiKey = "{file:${llm.apiKeyFile}}";
        };
        models = lib.mapAttrs (_: m: {
          inherit (m) name;
          tool_call = true;
          reasoning = true;
          # moet gelijk zijn aan --ctx-size, anders weet OpenCode niet wanneer
          # de context vol raakt
          limit = {
            context = m.ctx;
            inherit (m) output;
          };
        }) llm.models;
      };
      permission = {
        edit = "ask";
        webfetch = "deny";
        bash = {
          "*" = "ask";
          "git status*" = "allow";
          "git diff*" = "allow";
        };
      };
    };
  };

  # Geen modellenlijst van models.dev ophalen
  home.sessionVariables.OPENCODE_DISABLE_MODELS_FETCH = "1";

  # Artoo tegen llama-server. De sleutel staat hier niet: de store is voor
  # iedereen leesbaar en de sleutel bestaat pas na de eerste start van
  # llama-cpp-api-key. Die komt uit ARTOO_PROVIDER_API_KEY hieronder.
  # Let op: .artoo/settings.json in de repo zelf gaat hier nog boven.
  xdg.configFile."artoo/settings.json".text = builtins.toJSON {
    Provider = {
      BaseUrl = "${llm.baseUrl}/v1";
      Model = llm.defaultModel; # moet een modelnaam uit shared/llm.nix zijn
    };
  };

  # Leest de sleutel pas bij het starten van de shell, dus een nieuwe sleutel
  # werkt zonder rebuild (wel een nieuwe shell openen)
  programs.bash.initExtra = ''
    if [ -r ${llm.apiKeyFile} ]; then
      export ARTOO_PROVIDER_API_KEY="$(< ${llm.apiKeyFile})"
    fi
  '';

  home.packages = [
    pkgs-unstable.claude-code
    claude-local
    llm-download
  ];
}
