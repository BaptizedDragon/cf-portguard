# Architecture

## Components

- `config.zig` parses the deliberately small line-oriented format, validates ports, merges overlapping intervals, and separates trusted CIDRs by address family.
- `cidr.zig` validates numeric IPv4/IPv6 CIDRs with Zig's standard IP parser and enforces prefix bounds.
- `cloudflare.zig` uses `std.http.Client` with TLS to fetch Cloudflare's public IP endpoint and validates its typed JSON response.
- `nftables.zig` is a pure, deterministic renderer for the exclusively owned `inet cf_portguard` table.
- `command.zig` implements the CLI, probes `nft`, and applies a rendered transaction through an explicit child-process argument vector and stdin.
- `deploy.zig` is a native workstation helper used by `make deploy`. It validates environment-supplied host/ports, transfers a cross-compiled static binary and fixed packaging artifacts, and performs narrowly defined remote installation steps through explicit `scp`/`ssh` argument vectors.

## Data and reconciliation flow

The command reads and fully validates local configuration before fetching the Cloudflare API. The API response must be successful and contain non-empty, correctly typed IPv4 and IPv6 CIDR lists plus a non-empty `etag`. Only then is a complete ruleset constructed.

For an existing table, the transaction contains `delete table inet cf_portguard` followed by creation of the complete replacement. Both operations are in one nftables batch submitted with `nft -f -`; nft validates and commits the batch atomically. For a first sync, the batch only creates the table. A probe determines which batch is appropriate. A race that invalidates that assumption makes the transaction fail rather than opening ports.

The input base chain runs at priority -10 with policy `accept`. It accepts loopback and approved IPv4/IPv6 sources only when the destination TCP port is protected, then rejects other traffic for those ports. Packets for all other ports fall through. An accept here does not override stricter decisions in other nftables base chains.

## systemd execution model

A hardened oneshot unit executes `sync`; a persistent timer triggers it after boot and about every six hours with randomized delay. The process is root because this implementation performs an explicit effective-UID safety check, while the unit bounds it to `CAP_NET_ADMIN`. Root plus a tight capability bounding set is used because nft's userspace/kernel interactions and common Ubuntu packaging are most predictable this way; the service does not receive an unrestricted capability set.

## Failure model

Configuration, HTTPS, HTTP status, JSON, CIDR, rendering, privilege, process, and transaction errors stop the run. No `nft` mutation occurs until all inputs are validated. Transaction failure rolls back the entire nftables batch, preserving the previously functioning managed table. If there is no table yet, a failed fetch or validation leaves the machine firewall unchanged.

The `etag` is logged for auditability. Reconciliation is intentionally still performed on every successful sync so local configuration changes and repaired drift take effect even when Cloudflare's list is unchanged.

## Remote deployment model

The build graph produces the deploy helper for the workstation and a ReleaseSafe `x86_64-linux-musl` or `aarch64-linux-musl` target binary. Ports are converted into the normal config format and passed through the same parser before any connection. A strict host grammar prevents an environment value from becoming an SSH option or remote shell fragment. Artifacts use a random, fixed-format `/tmp` basename and are installed to fixed destinations. The helper checks the deployed configuration and live Cloudflare response before enabling/syncing the service, and cleans up temporary uploads.

OpenSSH ultimately represents remote command arguments to the SSH server as a command string; cf-portguard does not use `sh -c`, interpolate ports into commands, or accept arbitrary remote command text. Automated deployment requires non-interactive sudo. Firewall failure safety remains owned by `sync`: until its final atomic nftables transaction succeeds, the last-known-good table is unchanged.
