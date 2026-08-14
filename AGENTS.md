# Codex project instructions

- Target stable Zig 0.16.0. Do not maintain Zig 0.15.x compatibility.
- Prefer Zig 0.16 standard-library facilities and keep third-party dependencies at zero where practical.
- Add or update tests for rule-generation and configuration changes.
- Never flush the global ruleset or modify unrelated firewall rules, policies, SSH, UFW, or iptables.
- Prioritize construct-validate-atomic-apply and last-known-good failure semantics.
- Keep README.md, architecture.md, and design.md aligned with actual behavior.
- Keep remote deployment inputs validated and passed through explicit process argument vectors; never interpolate them into shell commands.
