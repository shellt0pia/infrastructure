# Ingress: evaluations and open points

What was considered or rejected, and what is still pending. The resulting architecture is in [README.md](README.md).

## HSTS preload

Every response carries the `preload` token, which is harmless on its own. Submitting `shelltopia.org` to [hstspreload.org](https://hstspreload.org) would also require the apex to serve HTTPS with this header, and would force HTTPS on every subdomain in the browsers, permanently. Not planned.

## Post-quantum

The [NSA advisory](https://www.nsa.gov/Press-Room/Press-Releases-Statements/Press-Release-View/Article/4662430/nsa-advises-immediate-transition-to-post-quantum-cryptography-to-protect-nation/) of December 2026 asks for an immediate move to post-quantum cryptography. [Reading of Filippo Valsorda](https://words.filippo.io/nsa-advisory/): the 256-bit curves (P-256, X25519, Ed25519) may be broken by a classical attack, P-384 and RSA are fine for now, ML-KEM and ML-DSA are not affected. A reading, not a confirmation.

- **Key exchange.** `X25519MLKEM768` first: its security rests on ML-KEM. `X25519` and `P-256` stay as fallbacks for the clients without ML-KEM until the reading is confirmed, then `[X25519MLKEM768, P-384]` ([roadmap](../roadmap.md#ingress)). The fallbacks do not weaken a client that offers ML-KEM.
- **Certificate.** ECDSA P-384 since December 2026 (was P-256). Less urgent than the key exchange: a weak certificate key allows impersonation, not decrypting recorded traffic.
- **HTTP/3.** ML-KEM too. Checked on 2026-12-03 on the internal Gateway, with Envoy Gateway 1.10 (Envoy 1.40): `X25519MLKEM768` and the P-384 certificate over TCP and HTTP/3, with curl and Firefox. Not checked: whether QUIC follows `ecdhCurves` or defaults of Envoy that include ML-KEM, the current list cannot tell them apart. Once the 256-bit curves are dropped, a client offering only `X25519` must fail over HTTP/3 too.

## Rejected options

| Option | Why not |
| --- | --- |
| Gateway API of Cilium | Stays disabled. Envoy Gateway is more complete (client, backend and security policies, PROXY protocol, HTTP/3) and its proxies are separate from the CNI. |
| Plain port forwarding of 80/443 for IPv4 during the migration | `home` still serves names on the same ports: HAProxy routes on the SNI and the Host header. It goes away with `home` ([procedure](runbook.md#removing-haproxy)). |
| HTTP/3 behind HAProxy | HAProxy cannot forward QUIC: HTTP/3 is on the internal Gateway only. |
| Allow-list of the clients of the `internal` Gateway (`SecurityPolicy`, RFC 1918 and `fd00::/8`) | Removed on 2026-11-13. Its addresses are private already: it only protected a route attached to it by mistake while its name is public, a risk accepted. Its routes rely on the login of the application, or on a `SecurityPolicy` with `oidc` on the route when the application has none (Hubble UI). |

## Open points

| Topic | Notes |
| --- | --- |
| Port forwarding instead of HAProxy | Once `home` is migrated: [procedure](runbook.md#removing-haproxy). |
| `ecdhCurves` | The names are passed as is to Envoy (BoringSSL). After an Envoy upgrade, check that the listeners are not rejected (logs of `envoy-gateway`) and that HTTP/3 still uses `X25519MLKEM768` ([post-quantum](#post-quantum)). |
| 256-bit curves | Kept as fallbacks until the reading of the NSA advisory is confirmed ([post-quantum](#post-quantum)). |
| Milkywan WireGuard tunnel | Stable public IPv4 and IPv6 prefix, in place: the `external` pool, the OPNsense prefix list and HAProxy are on it ([network](../network/milkywan.md)). Left: DNS ([roadmap](../roadmap.md#to-check-or-watch)). |
| Per-route needs at migration | Basic authentication (`SecurityPolicy` on the route), Plex over HTTPS to its backend (or *Secure connections: Preferred*). |
