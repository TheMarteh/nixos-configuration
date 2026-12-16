{ config, pkgs, ... }:

let
  # Flake bijwerken, het nieuwe systeem alvast bouwen (zonder te activeren) en
  # vertellen of nrs volstaat of dat het nrb moet worden.
  nfu = pkgs.writeShellApplication {
    name = "nfu";
    # nix en nh bewust niet: die van het systeem zelf gebruiken.
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      flake="$HOME/nixos-configuration"
      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT

      before=$(sha256sum "$flake/flake.lock")
      nix flake update --flake "$flake"
      if [ "$before" = "$(sha256sum "$flake/flake.lock")" ]; then
          echo "Niets bijgewerkt: alle inputs waren al actueel."
          exit 0
      fi

      echo
      echo "Nieuw systeem bouwen (nog niet activeren)..."
      # Toont meteen de pakketdiff t.o.v. het draaiende systeem. nrs/nrb zijn
      # daarna snel klaar: alles staat al in de store.
      nh os build -o "$tmp/result"

      # Zelfde vergelijking als switch-to-configuration: ander systemd-pad
      # betekent een herstart van systemd, en die breekt de Hyprland-sessie af.
      old_systemd=$(readlink -f /run/current-system/systemd)
      new_systemd=$(readlink -f "$tmp/result/systemd")
      old_kernel=$(readlink -f /run/booted-system/kernel)
      new_kernel=$(readlink -f "$tmp/result/kernel")

      echo
      if [ "$old_systemd" != "$new_systemd" ]; then
          echo ">> Gebruik nrb: systemd verandert (''${old_systemd#*-} -> ''${new_systemd#*-}),"
          echo "   een switch zou je sessie afbreken."
      elif [ "$old_kernel" != "$new_kernel" ]; then
          echo ">> nrs kan, maar de nieuwe kernel werkt pas na een reboot: nrb aanbevolen."
      else
          echo ">> Gebruik nrs: alles kan live geactiveerd worden."
      fi
      echo
      echo "Werkt alles? Commit dan met: git -C ~/nixos-configuration commit -m 'update flake inputs' flake.lock"
    '';
  };
in
{
  home.packages = [ nfu ];

  # fzf: Ctrl-R door de geschiedenis, Ctrl-T door bestanden.
  programs.fzf = {
    enable = true;
    enableBashIntegration = true;
  };

  # `z <deel van een pad>` springt naar mappen waar je vaak bent.
  programs.zoxide = {
    enable = true;
    enableBashIntegration = true;
  };

  programs.eza = {
    enable = true;
    enableBashIntegration = true; # zet ls/ll/la om
    icons = "auto";
    git = true;
  };

  # Geschiedenis in SQLite in plaats van .bash_history: doorzoekbaar en per map.
  programs.atuin = {
    enable = true;
    enableBashIntegration = true;
    flags = [ "--disable-up-arrow" ]; # pijl omhoog blijft gewoon de vorige regel
  };

  programs.starship = {
    enable = true;
    enableBashIntegration = true;
    # Bewust geen `settings`: dan schrijft home-manager hier geen bestand en
    # blijft dit pad de symlink naar het actieve palet. Zie theme/render.nix.
    configPath = "${config.home.homeDirectory}/.config/current-theme/starship.toml";
  };

  programs.bash = {
    enable = true;

    # Een VT houdt het palet dat hij bij de boot kreeg; wissel je daarna van
    # thema, dan klopt dat niet meer. De TTY's zijn van root, dus theme-set kan
    # er zelf niet bij -- bij het inloggen wel, want dan is de VT van jou.
    # Alleen op een echte console: in alacritty zou dit de terminal herkleuren.
    initExtra = ''
      if [ "$TERM" = linux ] && [ -r "$HOME/.config/current-theme/console.seq" ]; then
          cat "$HOME/.config/current-theme/console.seq"
      fi
    '';

    shellAliases = {
      btw = "echo I use NixOS, btw";
      # Dagelijks werk: pakket toevoegen, optie wijzigen, config aanpassen.
      nrs = "nh os switch"; # rebuild + switch, toont eerst een diff (vraagt zelf om sudo)

      # Activeer niet live, maar pas na een reboot. Nodig zodra de switch systemd
      # zelf herstart: dat herlaadt de user manager, waardoor UWSM's
      # wayland-session-bindpid wegvalt en die via OnSuccess= de hele
      # Hyprland-sessie afbreekt -- inclusief de terminal waarin de switch draait.
      #
      # `nfu` (hierboven) zegt na een update zelf of je nrs of nrb nodig hebt.
      nrb = "nh os boot && echo 'Klaar - herstart om de nieuwe generatie te gebruiken.'";
      # Via hyprshutdown, zodat apps eerst netjes afsluiten (`sudo reboot` omzeilt dit)
      reboot = "hyprshutdown -t 'Herstarten...' -p 'systemctl reboot'";
      poweroff = "hyprshutdown -t 'Afsluiten...' -p 'systemctl poweroff'";
    };
  };
}
