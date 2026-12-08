{ config, ... }:

let
  llm = import ../../shared/llm.nix;
  tailscale = config.services.tailscale.interfaceName; # tailscale0
in
{
  # Toegang van buitenaf (werk, onderweg) via Tailscale. SSH en llama-server zijn
  # bereikbaar over de tailnet en op het thuisnetwerk, niet vanaf internet.
  # Eenmalig na de switch: `sudo tailscale up` en in de Tailscale-admin
  # "Disable key expiry" voor deze machine, anders valt hij na 180 dagen weg.
  services.tailscale = {
    enable = true;
    openFirewall = true; # UDP 41641, voor directe verbindingen i.p.v. relays
  };

  services.openssh = {
    enable = true;
    openFirewall = false; # poort 22 alleen op Tailscale en thuiswifi (hieronder)
    settings = {
      PasswordAuthentication = false;
      # Staat in NixOS standaard aan en laat via PAM alsnog wachtwoorden toe
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
      AllowUsers = [ "steal" ];
    };
  };

  # Publieke SSH-sleutels uit 1Password (de privésleutels blijven daar).
  # Eén regel per sleutel, bv. "ssh-ed25519 AAAA... werklaptop".
  users.users.steal.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAID/4FzNIIsAXeM7JYWeKv6zExQPeA/qGxj1wiXq1p+ud 1password"
  ];

  networking.firewall.interfaces.${tailscale}.allowedTCPPorts = [
    22
    llm.port # llama-server; vraagt nog steeds de API-sleutel
  ];

  # Thuisnetwerk (ook nixos-steal.local); 8012 staat daar al open via ai.nix
  networking.firewall.interfaces.wlp7s0.allowedTCPPorts = [ 22 ];
}
