{
  lib,
  pkgs,
  pkgs-unstable,
  ...
}:

let
  llm = import ../../shared/llm.nix;

  # Alleen via deze interface is de server vanaf het thuisnetwerk bereikbaar
  lanInterface = "wlp7s0";

  # CUDA-build van unstable: bevat CPU-varianten met runtime-dispatch (o.a.
  # zen4/AVX-512). Dat telt, want de MoE-experts rekent de CPU uit. Stable
  # bouwt zonder die varianten. Staat op cache.nixos-cuda.org.
  #
  # Tijdelijk vastgezet op build 13642: NemoChonk vereist llama.cpp PR #35028
  # (17 december 2026), en die zit nog niet in 1.2.0 of ouder. Zodra unstable
  # iets nieuwers dan 1.2.0 heeft, geeft de rebuild een waarschuwing en kan
  # alles vanaf `.overrideAttrs` weg. Tot die tijd wordt dit lokaal
  # gecompileerd, daarom alleen voor de RTX 3070 (sm_86).
  llama-cpp =
    lib.warnIf (lib.versionOlder "1.2.0" pkgs-unstable.llama-cpp.version)
      "llama-cpp in nixpkgs-unstable is nieuwer dan 1.2.0: de vastgezette build in modules/nixos/ai.nix kan weg"
      (pkgs-unstable.llama-cpp.override { cudaSupport = true; }).overrideAttrs
      (old: {
        version = "1.2.0-b13642";
        src = pkgs-unstable.fetchFromGitHub {
          owner = "ggml-org";
          repo = "llama.cpp";
          tag = "b13642";
          hash = "sha256-Jp+9OXWNKxM3k0v0qaaYAJFgdLGDXzXb/t+GrjLBTz8=";
        };
        npmDepsHash = "sha256-DTRhawes52okfj8z8F5fhrU7KeAOUoxyAcb1xaaRyiw=";
        # latere -D-vlaggen winnen van die uit het recept
        cmakeFlags = old.cmakeFlags ++ [
          "-DLLAMA_BUILD_NUMBER=13642"
          "-DLLAMA_BUILD_COMMIT=b580dc1"
          "-DCMAKE_CUDA_ARCHITECTURES=86"
        ];
        doCheck = false;
      });
in
{
  # llama-server in routermodus: OpenAI- en Anthropic-compatibele API die een
  # model pas laadt bij het eerste verzoek ("model" in de body) en het na `ttl`
  # seconden zonder verzoeken weer uit het geheugen haalt. Er draait maar één
  # model tegelijk; vraag je een ander, dan wordt het vorige eerst gestopt.
  #
  # Bereikbaar vanaf het thuisnetwerk, dus elke API-aanroep vraagt de sleutel
  # (Authorization: Bearer of x-api-key), ook lokaal. Verkeer is onversleuteld
  # HTTP: alleen voor je eigen netwerk. Op http://localhost:8012 staat de
  # ingebouwde web-UI met modelkeuze; die vraagt om dezelfde sleutel.
  #
  # Sinds NixOS 26.11 gaat alles via `settings`: elke sleutel wordt een
  # llama-server-optie (`models-max = 1` -> `--models-max 1`).
  services.llama-cpp = {
    enable = true;
    package = llama-cpp;
    settings = {
      host = "0.0.0.0";
      inherit (llm) port;
      models-max = 1;
      # via LoadCredential hieronder; de service zelf kan het bestand van
      # steal niet lezen (DynamicUser)
      api-key-file = "/run/credentials/llama-cpp.service/api-key";

      # INI-bestand: [*] geldt voor alle modellen, daarna één sectie per
      # model. Sleutels zijn llama-server-opties zonder streepjes.
      models-preset = "${pkgs.writeText "llama-models.ini" (
        lib.generators.toINI { } (
          {
            "*" = {
              parallel = 1; # één gesprek; anders reserveert llama-server meer slots
              cache-type-k = "q8_0";
              cache-type-v = "q8_0";
            };
          }
          // lib.mapAttrs (
            _: m:
            {
              model = "${llm.modelDir}/${m.file}";
              ctx-size = m.ctx;
              sleep-idle-seconds = m.ttl;
            }
            // m.args
          ) llm.models
        )
      )}";
    };
  };

  systemd.services.llama-cpp = {
    requires = [ "llama-cpp-api-key.service" ];
    after = [ "llama-cpp-api-key.service" ];
    serviceConfig = {
      LoadCredential = "api-key:${llm.apiKeyFile}";
      # Bij geheugentekort eerst llama-server afschieten, niet de browser of
      # sessie (de modelprocessen erven dit van de router)
      OOMScoreAdjust = 500;
      RestartSec = lib.mkForce 3; # module: 300
    };
  };

  # Maakt eenmalig een willekeurige sleutel aan, buiten de Nix-store en git.
  # Neemt de sleutel van de vroegere llama-swap-opzet over, zodat Open WebUI
  # en andere apparaten blijven werken.
  systemd.services.llama-cpp-api-key = {
    description = "API-sleutel voor llama-server";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [
      pkgs.coreutils
      pkgs.openssl
    ];
    script = ''
      umask 077
      install -d -m 0755 ${dirOf llm.apiKeyFile}
      if [ ! -s ${llm.apiKeyFile} ] && [ -s /etc/llama-swap/api-key ]; then
        mv /etc/llama-swap/api-key ${llm.apiKeyFile}
      fi
      rm -f /etc/llama-swap/api-key.env
      rmdir --ignore-fail-on-non-empty /etc/llama-swap 2>/dev/null || true
      if [ ! -s ${llm.apiKeyFile} ]; then
        openssl rand -hex 32 > ${llm.apiKeyFile}
      fi
      chown steal:users ${llm.apiKeyFile}
      chmod 0600 ${llm.apiKeyFile}
    '';
  };

  networking.firewall.interfaces.${lanInterface}.allowedTCPPorts = [ llm.port ];

  # Modelmap: van steal (downloaden zonder sudo), leesbaar voor de service
  systemd.tmpfiles.rules = [ "d ${llm.modelDir} 0755 steal users - -" ];

  # llama-bench, llama-cli e.d. uit dezelfde build als de service
  environment.systemPackages = [ llama-cpp ];

  # Open WebUI: lokale modellen via llama-server, cloudmodellen via Ollama.
  # Let op: deze variabelen leest Open WebUI alleen bij de allereerste start;
  # daarna gelden de instellingen in Admin → Settings → Connections. De
  # API-sleutel (cat /etc/llama-cpp/api-key) vul je daar zelf in.
  services.open-webui = {
    enable = true;
    environment = {
      # standaardwaarden van de module (worden anders overschreven)
      SCARF_NO_ANALYTICS = "True";
      DO_NOT_TRACK = "True";
      ANONYMIZED_TELEMETRY = "False";

      OLLAMA_BASE_URL = "http://127.0.0.1:11434";
      OPENAI_API_BASE_URL = "${llm.baseUrl}/v1";
    };
  };
}
