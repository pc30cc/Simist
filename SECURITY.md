# Security

Pre-release research project; no supported release exists.

- Report suspected vulnerabilities privately to the project owner (contact channel to be
  defined by the owner; there is no public tracker). Do not include real phone numbers,
  messages, OTPs or audio in a report.
- Threat model: `docs/THREAT_MODEL.md`. Cryptography: no custom handshake; library choice in
  ADR-0005 (PROPOSED).
- Secrets never go into the repository, logs, fixtures or evidence.
