# The online server as a Synology package

`nix build .#server-spk` builds `result/trampoline-server-VERSION.spk`, a
package for Synology NAS running DSM 7 on 64-bit ARM (the DS418). Install
it with *Package Center → Manual Install*: DSM warns that it doesn't come
from Synology, which is expected.

- DSM runs it as its own unprivileged user (`conf/privilege`), with no
  access to the users' files.
- `scripts/start-stop-status` starts the server at boot, listening on
  127.0.0.1:47300 only (DSM's reverse proxy is what faces the Internet);
  its accounts, games and log are in `/var/packages/trampoline/var`.
- It carries its own glibc (in `lib/`, written into the program with
  `patchelf`): Godot's ARM64 build needs glibc 2.28 or newer, whatever
  DSM has.
- To shut an account out, on the NAS, as the package's user:

      sudo -u trampoline /var/packages/trampoline/target/bin/trampoline-server \
        --headless -- revoke NAME --data /var/packages/trampoline/var/server

## Reaching it from the Internet

Players connect to `wss://arbre-mojo.synology.me:20301`. DSM's reverse
proxy holds the TLS certificate and passes the connection on to
127.0.0.1:47300. The public port must lie in 16385-24575: the box shares
its IPv4 address with other customers and only forwards those ports to
us, and the same number has to work over IPv6.

- *Control Panel → Login Portal → Advanced → Reverse Proxy*: HTTPS,
  `arbre-mojo.synology.me`, 20301 → HTTP, `localhost`, 47300, with the
  *WebSocket* custom headers and timeouts raised to 3600 s (the server
  sends no keep-alive, and an idle game connection would otherwise drop
  after 60 s).
- *Control Panel → Security → Certificate → Settings*: the Let's Encrypt
  certificate for that proxy entry.
- DSM's firewall, if on, and the box: TCP 20301 open to the NAS, both IPv4
  (NAT/PAT, 20301 → 192.168.1.72:20301) and IPv6 (its firewall).

See doc/SERVER.md for what the server does and stores.
