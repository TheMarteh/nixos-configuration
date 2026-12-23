# Lokale LLM's via llama-server (llama.cpp) in routermodus. Eén bron voor
# poort, modelnamen en contextgroottes: modules/nixos/ai.nix maakt er de
# modelpresets van, home/ai.nix de OpenCode-provider, `claude-local` en
# `llm-download`.
#
# Modellen staan buiten /home (de service draait met ProtectHome) en worden
# niet door Nix gedownload: draai `llm-download` na een rebuild.
#
# `file` is "<eigen map>/<pad in de repo>". Zonder `include` haalt
# llm-download precies dat ene bestand op; met `include` (globs, relatief aan
# de repo) alles wat erop past, voor modellen die in delen geknipt zijn.
#
# `args` zijn llama-server-opties zonder streepjes, bv. { threads = 6; }.
# Kommagetallen als string ("0.6"), anders schrijft Nix "0.600000".
rec {
  port = 8012;
  baseUrl = "http://127.0.0.1:${toString port}";
  modelDir = "/srv/models";

  # API-sleutel (alleen de sleutel, eigenaar steal, 0600). Wordt bij de eerste
  # start aangemaakt door llama-cpp-api-key.service. Nieuwe sleutel: bestand
  # verwijderen en `systemctl restart llama-cpp-api-key llama-cpp` (die
  # oneshot blijft actief, dus alleen llama-cpp herstarten is niet genoeg).
  apiKeyFile = "/etc/llama-cpp/api-key";

  # Standaardmodel voor agents (OpenCode, claude-local)
  defaultModel = "qwen4-35b-a3b";

  # Qwen-aanbeveling voor thinking-modus / precies codeerwerk
  qwenSampling = {
    temp = "0.6";
    top-p = "0.95";
    top-k = 20;
    min-p = 0;
    presence-penalty = 0;
  };

  # Qwen4-aanbeveling voor thinking-modus (hogere temperatuur dan Qwen3.x)
  qwen4Sampling = qwenSampling // {
    temp = "1.0";
  };

  # Flint-aanbeveling (model card); min-p en presence-penalty staan al op 0
  flintSampling = {
    temp = "1.0";
    top-p = "0.95";
    top-k = 20;
  };

  # Muse-aanbeveling (Meta, model card)
  museSampling = {
    temp = "1.0";
    top-p = "0.95";
    top-k = 64;
  };

  # Mistral-aanbeveling (model card), voor elke reasoning effort
  nemochonkSampling = {
    temp = "1.0";
    top-p = "1.0";
    top-k = 0;
    min-p = "0.005";
  };

  models = {
    # Voor losse moeilijke vragen, niet voor agent-loops. MoE van 95B, 6,7B
    # actief. De experts zijn van zichzelf al 4-bit, dus Q4 is vrijwel het
    # origineel. Past niet in RAM + VRAM: via mmap komt een deel van de experts
    # steeds van de SSD, dus geen `load-mode = "none"`. Gemeten: 6-10 tok/s
    # schrijven. Inlezen leest per batch bijna alle experts; met batches van
    # 4096 gaat dat 4x zo snel als met 512 (166 tegen 42 tok/s). 8192 past
    # niet in het VRAM. Vereist llama.cpp met PR #35028 (zie ai.nix).
    "nemochonk-nano" = {
      name = "NemoChonk Nano";
      repo = "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF";
      # llama.cpp vindt het tweede deel zelf
      file = "nemochonk/UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00001-of-00002.gguf";
      include = [ "UD-Q4_K_XL/*" ]; # beide delen: 53,4 GB
      ctx = 131072;
      output = 16384;
      ttl = 900;
      args = {
        threads = 6;
        # Vaste verdeling (dezelfde die `fit` kiest) in plaats van `fit`: die
        # onthoudt na de slaapstand (`ttl`) maar de helft van zijn uitkomst.
        # Dan moet het hele model van 50 GB op de GPU en crasht het laden
        # (llama.cpp issue #24684).
        fit = "off";
        n-gpu-layers = 2;
        cpu-moe = true;
        batch-size = 4096;
        ubatch-size = 4096;
      }
      // nemochonkSampling;
    };

    # Langzaam maar slim: dicht model, dus elk token leest ~11 GB uit het RAM
    # (~5 tok/s). Voor losse moeilijke vragen, niet voor agent-loops.
    # DFlash-drafter uit dezelfde repo: met 3 tokens vooruit ~7,5 tok/s
    # (+50 %; bij lange context minder). Meer tokens vooruit is hier trager,
    # omdat de CPU het controlewerk doet. `fit` rekent de drafter niet mee,
    # vandaar fit-target 3700 (anders mislukt het laden).
    "muse-glimmer-1.5" = {
      name = "Muse Glimmer 1.5";
      repo = "unsloth/Muse-Glimmer-1.5-30B-GGUF";
      file = "muse/Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf"; # 15,7 GB
      include = [
        "Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf"
        "dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf" # 1,9 GB
      ];
      ctx = 131072;
      output = 16384;
      ttl = 900;
      args = {
        threads = 6;
        fit-target = 3700;
        spec-type = "draft-dflash";
        spec-draft-model = "${modelDir}/muse/dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf";
        spec-draft-n-max = 3;
      }
      // museSampling;
    };

    # Proefmodel naast Qwen4: MoE van 39,8B, ~2,5B actief, gemaakt voor
    # coding agents. 14 van de 49 lagen hebben volledige aandacht (4 KV-heads),
    # de rest een venster van 513 tokens: ~15 KiB KV per token in q8_0, dus
    # ~1,9 GB VRAM bij 128K. Net als bij Qwen4 met mmap (geen `load-mode`):
    # het bestand is groter dan dat van qwen3.6, en zo kan de kernel pagina's
    # loslaten in plaats van dat de OOM-killer ingrijpt.
    "flint-1.1" = {
      name = "Flint 1.1";
      repo = "unsloth/flint-v1.1-GGUF";
      file = "flint/flint-v1.1-UD-Q4_K_XL.gguf"; # 25,1 GB
      ctx = 131072;
      output = 32768; # model card: minstens 32K, redenering inbegrepen
      ttl = 900;
      args = {
        threads = 6;
        fit-target = 1536;
      }
      // flintSampling;
    };

    # MoE zoals qwen3.6 hieronder, plus een n-gramtabel van 20B parameters
    # (11,5 GB, het tweede deel) die per token maar een paar rijen leest.
    # llama.cpp leest die rijen op aanvraag van de schijf (--lazy-mode auto,
    # voor tensors > 4 GiB), maar alleen met mmap. Daarom hier géén
    # `load-mode = "none"`: anders gaat ook de tabel in het RAM en past het
    # niet meer. Vereist llama.cpp >= 1.1.1 (Qwen4-ondersteuning).
    "qwen4-35b-a3b" = {
      name = "Qwen4 35B-A3B";
      repo = "unsloth/Qwen4-35B-A3B-GGUF";
      # llama.cpp vindt het tweede deel zelf
      file = "qwen4/UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf"; # 24,7 GB
      include = [ "UD-Q4_K_XL/*" ]; # beide delen: 36,2 GB
      ctx = 131072;
      output = 16384;
      ttl = 900;
      args = {
        threads = 6;
        fit-target = 1536;
      }
      // qwen4Sampling;
    };

    # MoE: aandacht + KV-cache op de GPU, experts in het RAM (ca. 17 GB).
    # `fit` (standaard aan) kiest zelf hoeveel experts naar de CPU gaan;
    # fit-target houdt marge vrij voor de desktop.
    "qwen3.6-35b-a3b" = {
      name = "Qwen3.6 35B-A3B";
      repo = "unsloth/Qwen3.6-35B-A3B-GGUF";
      file = "qwen36/Qwen3.6-35B-A3B-UD-Q4_K_XL.gguf"; # 22,4 GB
      # OpenCode's systeemprompt alleen is al ~14K tokens
      ctx = 131072;
      output = 16384;
      ttl = 900; # na 15 min zonder verzoeken uit het geheugen
      args = {
        load-mode = "none"; # experts vooraf in RAM (vervangt --no-mmap)
        threads = 6; # fysieke kernen van de 7600X
        fit-target = 1536;
      }
      // qwenSampling;
    };

    # Klein model dat volledig in de 8 GB VRAM past
    "qwen3.5-9b" = {
      name = "Qwen3.5 9B";
      repo = "unsloth/Qwen3.5-9B-GGUF";
      file = "qwen35/Qwen3.5-9B-Q4_K_M.gguf"; # 5,7 GB
      ctx = 32768;
      output = 8192;
      ttl = 600;
      args = qwenSampling;
    };
  };
}
