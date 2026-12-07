# Copilot instructions

Guidance for GitHub Copilot code review and chat in this repository lives in
[`AGENTS.md`](../AGENTS.md), which describes what the repository is, its layout, how the SDK
works and the conventions a change must follow, and in
[`ai-rules/pr-review.md`](../ai-rules/pr-review.md), which ranks what a review should look
for. Copilot code review reads `AGENTS.md` on its own; read both before reviewing or
answering here.

## Do not report

- **Markdown tables with leading pipes.** Tables are GitHub-flavored Markdown with a leading and
  a trailing pipe on every row and a `|---|---|` delimiter row. That is standard syntax, renders
  correctly on GitHub, and is not a double pipe or an empty first column. Report a table only
  when a row literally contains `||` or its pipe count differs from the header row's.
- **Text that mirrors the Python repository.** `Spec/`, `Schemas/`, `Conformance/` and the shared
  docs (`MAINTAINERS.md`, `ADOPTERS.md`, `IMPLEMENTATIONS.md`) are kept the same in both
  repositories on purpose. A wording suggestion is welcome; "this duplicates the other
  repository" is not a finding.
