# jc-guard (default deny between containers)

Docker lets every container open connections to the server, to the ports other containers publish on
`172.17.0.1`, and to the whole home network. `jc-guard` closes all of that, for every Docker bridge at once,
including the networks of services installed later. What stays open: the internet, a container's own network, and
the connections listed in `/etc/junkyard/guard.allow`:

    from | address it dials | tcp ports | why
    172.30.100.10|172.17.0.1|22|n8n: jc-ops over SSH

A network that never needs the internet can lose it too, so a hole in that service has nowhere to send your files:

    172.30.118.0/24|no-internet|-|files: they hold private files and never need it

Docker's own DNS still answers names there; close it in the compose file with `dns: ["127.0.0.1"]`.

The exceptions in `/etc/junkyard/isolate/*.conf` (see `../isolate`) count too. Refused tries are in the kernel log:
`journalctl -k -g JC-DENY`.

    install -m 755 jc-guard /usr/local/sbin/
    install -m 644 jc-guard.service /etc/systemd/system/
    install -m 600 guard.allow.example /etc/junkyard/guard.allow      # keep only what is installed
    systemctl enable --now jc-guard

- The rules are checked first and loaded in one step: a mistake in the file changes nothing.
- The compose files must name their bridges `br-...` (Docker's automatic names already are).
- It covers IPv4. Docker networks have no IPv6 unless you turn it on; if you do, write the same rules for `ip6tables`.
- If the kernel module `br_netfilter` is loaded (Kubernetes tools load it), restart `jc-guard` after creating a network.

Tests, with real connections (in a throwaway container, never on the real firewall):
`docker run --rm --privileged -v "$PWD":/t:ro alpine:3.22 sh /t/test.sh`
