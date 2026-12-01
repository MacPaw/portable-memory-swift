# Adopters and evaluators

Organizations and projects that use or have evaluated Portable Memory, each with a **public
reference**. Affiliation with MacPaw, the project's steward, is stated where it applies.
Entries are added by pull request; a private or unverifiable reference does not qualify. This
file is identical in both reference-SDK repositories.

## Production use

| Who | What | Since | Public reference | Affiliation |
|---|---|---|---|---|
| [Eney](https://eney.ai) | The macOS assistant imports and exports its memory as `.mem` bundles through the Swift SDK (memory import, chat-memory bundles) | Eney 0.22, October 2026 | [eney.ai](https://eney.ai); SDK pinned at `portable-memory-swift` 0.3.0 | **MacPaw product** — the steward's own adoption, listed for completeness; it does not count as unaffiliated use |

## Evaluations and research

| Who | What | Date | Public reference |
|---|---|---|---|
| **MemShift** — Zichuan Xu, Haochen Zhang, Yuyang Dong, Makoto Onizuka, Chuan Xiao (Osaka University and co-authors) | A benchmark for LLM-derived personal memory whose *export* shift exports a memory to Portable Memory and imports it in a second implementation, built on the Python reference SDK 0.3.0 | November 2026 | [arXiv 2611.02338](https://arxiv.org/abs/2611.02338) · [zichuanxu/memshift](https://github.com/zichuanxu/memshift) (`src/memshift/adapters/mem_export.py`) |

## Adding an entry

Open a pull request that adds one row with a link anyone can open: a release note, a repository,
a paper, a public post. Say whether the use is production, evaluation, or research, and name the
SDK or implementation involved. If you would rather be asked first, open an issue and we will do
the asking.
