# The online server as a Synology package

`nix build .#server-spk` builds `result/trampoline-server-VERSION.spk`, a
package for Synology NAS running DSM 7 on 64-bit ARM (the DS418); each
GitHub Release carries it too, as `trampoline-vVERSION-server.spk`. Install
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
- *Trampoline* in DSM's main menu (administrators only) lists the accounts and makes a code for a player who lost
  their only device (`ui/`). `ui/accounts.cgi` checks the DSM session with
  Synology's `authenticate.cgi`, then runs the server program's `code`.
  - It opens in a DSM window (`ui/trampoline.js`): DSM refuses to open a
    plain link (`"type": "url"`) through QuickConnect.
  - Synology doesn't document which user DSM runs such a page as. If the
    page says it can't change the accounts, run the command below with
    `code NAME` instead of `revoke NAME`: by SSH, or as a root task in
    *Control Panel → Task Scheduler*, its output under *Action → View
    Result*.
- To shut an account out, on the NAS, as the package's user:

      sudo -u trampoline /var/packages/trampoline/target/bin/trampoline-server \
        --headless -- revoke NAME --data /var/packages/trampoline/var/server

## Reaching it from the Internet

Players connect to `wss://arbre-mojo.synology.me:20301`. DSM's reverse
proxy holds the TLS certificate and passes the connection on to
127.0.0.1:47300. The public port must lie in 16385-24575: the box shares
its IPv4 address with other customers and only forwards those ports to
us, and the same number has to work over IPv6.

- *Control Panel → Login Portal → Advanced → Reverse Proxy*: HTTPS, any
  host (`*`), 20301 → HTTP, `localhost`, 47300, with the *WebSocket* custom
  headers and timeouts raised to 3600 s.
  - Any host: the game tries the server's IPv6 address first (at home the
    Bbox doesn't lead the public IPv4 back to the NAS) and then sends that
    address as its Host. An entry for `arbre-mojo.synology.me` only would
    turn every such connection away, with nothing saying why.
  - The headers make the proxy pass WebSockets on.
  - The timeouts keep an idle game connection open (the game also pings
    every 20 s; the default is 60 s).
- *Control Panel → Security → Certificate → Settings*: the Let's Encrypt
  certificate for that proxy entry.
- DSM's firewall, if on, and the box: TCP 20301 open to the NAS, both IPv4
  (NAT/PAT, 20301 → 192.168.1.72:20301) and IPv6 (its firewall).

See doc/SERVER.md for what the server does and stores.
