# Governance

Portable Memory is an **open format proposal**, not a standard decreed by one company.
This document describes how it is stewarded today, who maintains it, and how that is
intended to evolve.

## Current model: open steward

MacPaw currently **stewards** the project: it maintains the reference SDKs, the spec, and
the schemas, and it has final say on what merges. This is the honest state of a young
project — not an endorsement of single-vendor control. Everything happens in the open:
public repos, public issues, public discussion, MIT license.

There are **two reference SDKs** — this Swift one and the
[Python SDK](https://github.com/MacPaw/portable-memory). Both are stewarded by MacPaw
and both are held to the same normative spec. They must stay **in sync**: a
format-affecting change lands in both, and their canonical serialization is byte-for-byte
identical (spec §1.1), verified against the shared conformance fixture.

## How decisions are made

- **Code changes** — proposed by PR, reviewed by a maintainer, merged by lazy consensus
  (no sustained objection) plus maintainer approval.
- **Spec / format changes** — proposed via a **Spec change** issue and discussed before
  implementation. Anything that alters the on-disk format, schemas, or a normative
  requirement is a spec change, and it must land in **both** reference SDKs before the
  format version is bumped.
- **RFCs** — a format change with design choices worth a record goes through an RFC in
  [`Spec/rfcs/`](Spec/rfcs): a numbered document, a tracking issue, a comment period of
  at least three weeks, the open questions answered in the issue, and a status line
  (Draft → Accepted → Implemented, or Withdrawn). A comment period that ends without
  objections is recorded as such; the resolutions are still written down.
- **Versioning** — the on-disk `format` is semver (independent of either SDK's package
  version). A **backward-compatible** addition bumps the minor; a **breaking** change
  bumps the major and requires a migration note. Unknown fields/kinds always round-trip,
  so minor additions never break older readers.

## Maintainers

The current maintainers are listed in [`MAINTAINERS.md`](MAINTAINERS.md). The two
reference SDKs share one maintainer list. A maintainer can approve and merge pull
requests, cut releases ([`RELEASING.md`](RELEASING.md)), triage private security reports
([`SECURITY.md`](SECURITY.md)), and has a vote on spec changes.

### How maintainers are added

1. **Nomination.** Any maintainer may nominate a contributor after sustained,
   high-quality involvement. The usual bar is three or more merged, non-trivial pull
   requests over at least three months; an independent implementation kept conformant
   with the spec; or authorship of an accepted RFC. Affiliation does not matter.
   Maintainers from outside MacPaw are actively sought — the aim is that no single
   organization holds every seat.
2. **Decision.** The nomination is a pull request that adds the person to
   `MAINTAINERS.md` in both repositories. It merges by lazy consensus of the current
   maintainers after seven days with no sustained objection. An objection is discussed
   in the open, on that pull request.
3. **Onboarding.** The new maintainer receives merge rights on both repositories and is
   added to the recipients of private security advisories.

### What maintainers commit to

- Acknowledge new pull requests and issues within five business days.
- Enforce the DCO sign-off, CI, and the Code of Conduct on every merge.
- Keep the Swift and Python SDKs byte-identical for format-affecting changes.
- Decide in public — issues, pull requests, and RFC threads — never in private channels.

### Stepping down and removal

- A maintainer may step down at any time by a pull request to `MAINTAINERS.md`; they
  move to the **Emeritus** list.
- A maintainer with no review, merge, or release activity for six months is asked whether
  they wish to continue; without an answer within thirty days they move to Emeritus by
  lazy consensus of the others.
- Removal for Code of Conduct violations follows the enforcement process in
  [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md) and is decided by consensus of the other
  maintainers.

### Changing this document

Changes to governance are proposed by pull request, stay open for at least seven days,
and merge by lazy consensus of the maintainers. Material changes are announced in
[`CHANGELOG.md`](CHANGELOG.md).

## Compatibility policy

- Readers preserve unknown fields (`ext`) and unknown kinds (passthrough) verbatim, so a
  newer bundle never loses data in an older reader.
- Deprecations are announced in [`CHANGELOG.md`](CHANGELOG.md) at least one minor format
  version before removal.

## Where this is headed

The goal is a genuinely neutral standard. As independent implementations and adopters
appear, we intend to:

1. Add **maintainers from outside MacPaw** through the process above.
2. Keep every format change on the **RFC process** — in place since format 1.1
   (RFC-0001 to RFC-0003) — so more than one implementation can be kept in sync.
3. Move the spec to a **vendor-neutral home** (a foundation or neutral org) when adoption
   justifies it.

If you are implementing Portable Memory in another language or product and want a say in
its direction, open an issue — that is exactly the involvement this project needs.

## Code of conduct

Participation is governed by the [Contributor Covenant](CODE_OF_CONDUCT.md).
