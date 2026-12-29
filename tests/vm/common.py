import json


def check_accounts(m):
    with subtest(f"{m.name}: locked root and no empty passwords"):
        root_hash = m.succeed("getent shadow root | cut -d: -f2").strip()
        assert root_hash.startswith("!") or root_hash == "*", "root is not locked"
        empty = m.succeed("""getent shadow | awk -F: '$2 == "" {print $1}'""")
        assert not empty, f"accounts with empty passwords: {empty}"


def check_ssh(m, *, password_login):
    with subtest(f"{m.name}: SSH login policy"):
        m.wait_for_unit("sshd.service")
        sshd = m.succeed("sshd -T -f /etc/ssh/sshd_config").lower().splitlines()
        for setting in [
            "passwordauthentication " + ("yes" if password_login else "no"),
            "pubkeyauthentication yes",
            "kbdinteractiveauthentication no",
            "permitrootlogin no",
            "permitemptypasswords no",
        ]:
            assert setting in sshd, f"sshd -T lacks {setting!r}"


def check_security(m, user="vex", *, password_login=False):
    check_accounts(m)
    check_ssh(m, password_login=password_login)

    with subtest(f"{m.name}: no authorized keys ship with the system"):
        m.succeed(f"id -nG {user} | grep -qw wheel")
        m.succeed(f"""
            for file in /root/.ssh/authorized_keys* /home/{user}/.ssh/authorized_keys* /etc/ssh/authorized_keys.d/*; do
                test ! -s "$file" || {{ echo "$file"; exit 1; }}
            done
        """)

    with subtest(f"{m.name}: configured locale and time zone"):
        assert "LANG=de_DE.UTF-8" in m.succeed("localectl status")
        assert m.succeed("timedatectl show -p Timezone --value").strip() == "Europe/Berlin"

    with subtest(f"{m.name}: only SSH listens on TCP beyond loopback"):
        ports = set()
        for line in m.succeed("ss -Hltn").splitlines():
            address, port = line.split()[3].rsplit(":", 1)
            if not address.startswith("127.") and address != "[::1]":
                ports.add(port)
        assert ports == {"22"}, f"unexpected listening TCP ports: {ports}"


def check_gnome(m, user="gdm-greeter", session_class="greeter"):
    m.wait_for_unit("display-manager.service")
    m.wait_until_succeeds(f"pgrep -u {user} -f gnome-shell")
    session = m.succeed("loginctl show-seat seat0 -p ActiveSession --value").strip()
    assert session, "no active session on seat0"
    info = m.succeed(f"loginctl show-session {session}").splitlines()
    for prop in [f"Name={user}", f"Class={session_class}", "Type=wayland", "Active=yes"]:
        assert prop in info, info


def check_htpc(m, user):
    check_gnome(m, user, "user")
    m.wait_for_unit("graphical-session.target", user=user)
    m.wait_for_unit("vextheater.service", user=user)
    launcher = m.get_unit_info("vextheater.service", user=user)
    assert launcher["SubState"] == "running" and int(launcher["MainPID"]) > 0, launcher


def check_headless(m):
    sessions = m.succeed("loginctl list-sessions --no-legend")
    for line in sessions.splitlines():
        info = m.succeed(f"loginctl show-session {line.split()[0]}").splitlines()
        assert not {"Class=greeter", "Type=wayland", "Type=x11"}.intersection(info), info
    m.fail("systemctl cat display-manager.service")
    m.fail("command -v gnome-shell")


# `image` is tests/vm/container-image.nix.
def check_containers(m, image, user="vex"):
    socket = "/run/docker.sock"
    ping = f"curl -sf --max-time 30 --unix-socket {socket} http://localhost/_ping"

    with subtest(f"{m.name}: the Docker socket is Podman's and root only"):
        m.wait_for_unit("podman.socket")
        assert m.succeed(ping).strip() == "OK"
        m.fail(f"id -nG {user} | grep -qw podman")
        m.fail(f"su {user} -c '{ping}'")
        m.fail("systemctl is-active podman-prune.timer")

    with subtest(f"{m.name}: root containers, seen on the socket, resolve each other by name"):
        m.succeed(f"docker load -i {image}")
        m.succeed("docker run -d --name web vexos-test httpd -f -h /www")
        listed = m.succeed(f"curl -sf --max-time 30 --unix-socket {socket} http://localhost/containers/json")
        assert [c["Names"] for c in json.loads(listed)] == [["/web"]], listed
        m.wait_until_succeeds("docker run --rm vexos-test wget -T 5 -qO- http://web/ | grep -qx vexos-container", timeout=60)
        m.succeed("docker rm -f -t 0 web")

    with subtest(f"{m.name}: the user runs rootless containers"):
        m.succeed(f"loginctl enable-linger {user}")
        uid = m.succeed(f"id -u {user}").strip()
        m.wait_for_unit(f"user@{uid}.service")

        def docker(command):
            return m.succeed(f"su -l {user} -c 'XDG_RUNTIME_DIR=/run/user/{uid} docker {command}'")

        docker(f"load -i {image}")
        assert docker("info --format {{.Host.Security.Rootless}}").strip() == "true"
        assert docker("run --rm vexos-test cat /www/index.html").strip() == "vexos-container"
        m.succeed(f"loginctl disable-linger {user}")
