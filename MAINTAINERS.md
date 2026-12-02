# Maintainers

Who maintains Portable Memory, and what that means. How maintainers are added, step down,
or are removed is defined in [`GOVERNANCE.md`](GOVERNANCE.md#maintainers). The two
reference SDKs — this Swift one and the [Python SDK](https://github.com/MacPaw/portable-memory) — share this
list; the file is identical in both repositories.

## Current maintainers

| Name | GitHub | Affiliation | Since | Focus |
|---|---|---|---|---|
| Sergii Kryvoblotskyi | [@Krivoblotsky](https://github.com/Krivoblotsky) | MacPaw | 2026-06 | Specification, JSON Schemas, conformance kit, RFC process, Python and Swift SDKs, releases |
| Oleksii Nezhyborets | [@nezhyborets](https://github.com/nezhyborets) | Independent | 2026-12 | Pull-request review and merges in both repositories, Swift SDK, releases |

Maintainers from outside MacPaw remain actively sought; nominations follow
[`GOVERNANCE.md`](GOVERNANCE.md#how-maintainers-are-added). An implementer in another
language, or a product that ships `.mem` import and export, is the natural candidate for
the next seat.

## Emeritus

None yet.

## Responsibilities

- Review and merge pull requests (DCO sign-off, CI, Code of Conduct), and acknowledge new
  issues and pull requests within five business days.
- Run the RFC process for format changes and keep both SDKs byte-identical.
- Cut releases per [`RELEASING.md`](RELEASING.md) — same version, same day, in both
  repositories.
- Receive and triage private security reports per [`SECURITY.md`](SECURITY.md).

## Contact

- Public: [issues](https://github.com/MacPaw/portable-memory-swift/issues) and [Discussions](https://github.com/MacPaw/portable-memory-swift/discussions).
- Private (security reports, Code of Conduct): **tech-research@macpaw.com**.
