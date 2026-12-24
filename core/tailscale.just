# Tailscale recipe (docs/adr/0022-network-settings.md), on machines that run the daemon.

# Join this machine to your tailnet: opens a login link, then lets your user run tailscale without sudo.
[group('Network')]
setup-tailscale:
    sudo tailscale up --operator={{ quote(env('USER')) }} --accept-routes=false
