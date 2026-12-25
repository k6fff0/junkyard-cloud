# jc-audit (the security check)

Looks at the server as it really is and changes nothing. About a minute:

    sudo jc-audit              # everything
    sudo jc-audit --offline    # without asking GitHub about published security holes

| It checks | How |
|---|---|
| SSH | the values sshd really uses (`sshd -T`), and `Match` blocks that turn passwords on again |
| who can log in | every key in every `authorized_keys`, for the owner to recognize; `sudo` rules that give root away |
| files | secrets in `/etc/junkyard` and `/opt/junkyard` that any local user can read |
| ports | containers published on every address (Docker skips `ufw`) |
| containers | full power over the server, `docker.sock`, a whole disk mounted, unpinned versions, shared databases |
| isolation | from inside each container it tries to open everything that listens on the server, in the other containers and on the router, and compares with `guard.allow` |
| no internet | networks with a `no-internet` line in `guard.allow`: tried from inside, with addresses the server itself can open at that moment |
| versions | the security advisories each project published on GitHub, against the exact version that runs; waiting system updates |

`FAIL` = fix it, `WARN` = fix it or accept it knowingly, `LOOK` = only the owner can judge. To accept a finding, write
`part of the line | why` in `/etc/junkyard/audit.accept`: it stays in the report, with the reason. The exit code is 1
while a `FAIL` is left.

GitHub answers 60 questions an hour without an account: after "rate limit", wait, or set `GITHUB_TOKEN`. Only the
names of the public projects are sent. A project that publishes its holes elsewhere (nginx, Postgres, Redis) is not
covered: keep those on a supported release line.

Tests: `python3 -m unittest test_audit` (no server needed), and in a throwaway container:
`docker run --rm --privileged -v "$PWD/..":/c:ro docker:29-dind sh /c/audit/test.sh` (a careless server, then the same
one put right, with real containers and `jc-guard`).
