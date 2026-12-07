# Ingress Traffic

Brief description of how requests reach various services from the internet, at home and over NetBird in my cluster.

| Destination | Internet | NetBird | LAN |
|---|---|---|---|
| public.domain.tld | Yes | Yes | Yes |
| private.domain.tld | No | Yes | Yes |
| local.domain.tld | No | No | Yes |

![A device away from home reaches Caddy through public DNS, frps on the VPS and frpc. Caddy serves public names and sign-in, and blocks private and local names.](ingress/internet.svg)

- **One wildcard** in public DNS sends every name to the VPS, private ones included, so the answer to those is decided at Caddy.
- **frps takes all public traffic** and passes each TCP stream untouched down the frpc tunnel. It also adds a PROXY header, so Caddy sees the real client address.
- **From frp**, Caddy serves only the public names. Everything else and custom local paths like `/admin` get blocked.

![A device at home asks OpenWrt for a name, gets Caddy's address and reaches Caddy, which serves public, private and local names and sign-in.](ingress/lan.svg)

- **OpenWrt answers** every site's name with Caddy's address, so devices at home go straight to Caddy.
- **OpenWrt routes into OVN**, so Caddy sees the device own LAN address and serves every site.
- **With NetBird on at home** the off-LAN posture check keeps the device off the tunnel, so local names still load.

![A device away from home sends DNS and HTTPS through a WireGuard tunnel to the Cluster, which forwards them through OpenWrt to Caddy. Caddy serves public and private names and sign-in, and blocks local names.](ingress/netbird.svg)

- **A nameserver rule** sends every domain.tld lookup through the tunnel to OpenWrt, so names resolve exactly as they do at home.
- **The Cluster masquerades**. Caddy sees the routing peer's LAN address, which is how it tells NetBird apart from LAN and blocks local names.
- **The policies** reach only Caddy and OpenWrt's DNS. Nothing else on the LAN or in OVN is reachable through the tunnel.

![The device signs in through the VPS at the NetBird server and Authelia, which checks LLDAP. The device and the Cluster keep control connections to the NetBird server. Both look up their public address with STUN, then build a WireGuard tunnel between them.](ingress/netbird-setup.svg)

- **The NetBird server name** resolves to the VPS everywhere, so control traffic never depends on the tunnel it sets up.
- **Sign-in** goes from NetBird login to Authelia over OIDC. Authelia checks the user is in the required groups and asks for the second factor.
- **A public STUN server** tells each peer which address it appears from. One in the cluster would only see frpc, but running our own on the VPS should be possible. If the peers fail to connect directly, the NetBird server relays, encrypted end to end.
