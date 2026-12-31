# `kuma URL setup|check`: Uptime Kuma's interface speaks Socket.IO only.
pkgs:
pkgs.writers.writePython3Bin "kuma" {
  libraries = ps: [
    ps.python-socketio
    ps.requests
    ps.websocket-client
  ];
} (builtins.readFile ./kuma.py)
