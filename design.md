# Design decisions

## nftables and isolated ownership

nftables provides native IPv4/IPv6 sets and atomic batch transactions. The project owns only `inet cf_portguard`; it never flushes the global ruleset, changes another chain or policy, manages UFW, touches SSH, or emits iptables rules. A separate base chain makes interaction explicit: non-protected traffic is accepted onward, while rejected protected traffic is decided early.

## Oneshot service instead of daemon

Cloudflare ranges change infrequently. A systemd timer gives restart, logging, scheduling, and boot integration without a resident privileged process. Six-hour refreshes balance freshness and API traffic.

## No external Zig dependencies

Zig 0.16 supplies HTTPS, JSON, IP parsing, allocation, and process APIs. Avoiding packages reduces supply-chain surface in security-sensitive software.

## Source of truth and last-known-good state

The public, unauthenticated `https://api.cloudflare.com/client/v4/ips` endpoint is authoritative. Both address families and the response `etag` are required. The tool never substitutes compiled-in ranges because silently stale data is harder to reason about. It constructs and validates a replacement before one atomic apply, preserving the existing table on all earlier failures and on transaction rejection.

## Simple configuration

Only `ports` and repeatable `trusted_cidr` keys are supported. Comments and harmless whitespace are accepted. A small parser is auditable and avoids ambiguity and parser dependencies. Port ranges are sorted and merged; trusted CIDRs are de-duplicated.

## Etag behavior

The etag is validated and logged. It is not used as the sole skip key: local port/trust changes and external drift can require reconciliation while Cloudflare's etag stays constant. A future state database could combine the etag with a configuration/rules hash, but additional writable persistent state is not currently justified.

## Zig remote deploy helper

A small Makefile provides a memorable entry point, but all deployment decisions and validation live in Zig. Environment variables avoid Make recipe interpolation. The deploy helper directly spawns `scp` and `ssh` with explicit argument arrays, validates the restricted SSH destination grammar, and transfers the configuration as data rather than embedding ports in a remote command. It permits only fixed install, check, systemctl, status, and cleanup actions.

The deploy path overwrites the remote config because its explicit contract is to protect exactly the supplied ports with Cloudflare-only source ranges. Operators needing trusted CIDRs or configuration preservation should use manual deployment. Requiring non-interactive sudo makes automation predictable and avoids allocating an interactive SSH terminal inside the build.
