# MCP servers: design, directories and badges

The evidence behind the `tool-server` skill. Looked up 2026-12-22 unless a line
says otherwise. Pages marked *stored copy* came from a cache with the date given,
so the live page may differ.

## Contents

- [What directories complained about](#what-directories-complained-about)
- [Protocol](#protocol)
- [Glama's score](#glamas-score)
- [mcprush's score](#mcprushs-score)
- [Official registry](#official-registry)
- [Other directories](#other-directories)
- [Tool design and security](#tool-design-and-security)
- [Open points](#open-points)

## What directories complained about

From one real server, [drawspec](https://github.com/nuncaeslupus/drawspec), over
several releases. This is what the skill's Step 4 table is built from.

| Source | Complaint | Change | Where |
|---|---|---|---|
| Glama, first review (4.1 of 5) | names `validate`, `render`, `kinds` follow no pattern | `verb_noun` names | PR 129 |
| Glama, first review | no way to read the schema or fetch an example | `get_example`, `get_schema` | PR 129 |
| Glama, first review | `validate` and `render` overlap | each says when to use the other | PR 129 |
| Glama, second review (4.6 of 5) | Parameters at the baseline of 3 | formats, example values, how arguments interact | PR 130 |
| Glama, second review | Behaviour and Conciseness at 4 | cost of a call added; text the output schema repeats removed | PR 130 |
| mcprush | claim check failed | the token had come from the new-listing flow, not the claim flow | PRs 151, 152 |
| Code review | exceptions, unbounded refusals, path probing | clean errors, caps, one refusal message | PR 204 |

The audit script was run on both sides of PR 129: the parent commit gives two
gaps (naming; annotations missing on two tools), release 0.7.0 gives none. The
missing schema and example tools are a judgement it cannot make; the skill asks
for them in Step 1.

## Protocol

[Tools, revision 2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28/server/tools.md)
(stored copy, 2026-10-28):

- Names should be 1 to 128 characters of `A-Z a-z 0-9 _ - .`, unique in a server.
- A server with an `outputSchema` must return results that conform to it, and
  should repeat structured content as text for older clients.
- Input validation errors are tool results with `isError: true`; unknown tools and
  malformed requests are protocol errors.
- Tools should come in a deterministic order.
- Servers must validate inputs, control access, rate-limit and sanitize outputs.
- There is no session: state travels as a handle. Every request carries `_meta`
  with the protocol version, so the audit script falls back to that when a server
  refuses `initialize`.

## Glama's score

The [methodology page](https://glama.ai/mcp/methodology) names the dimensions but
no weights. They are in the source of [`tdqs` 0.1.0](https://pypi.org/project/tdqs/)
(Apache-2.0, specification 1.2), read directly:

- Weights: purpose 25, usage 20, behaviour 20, parameters 15, conciseness 10,
  completeness 10.
- Tiers: A from 3.5, B from 3, C from 2, D from 1.
- Descriptions are 0.6 × mean + 0.4 × minimum; overall is 0.7 × descriptions +
  0.3 × coherence, itself the mean of four scores.
- Hard rules: no description scores 1 throughout; repeating the name caps purpose
  at 2; contradicting an annotation scores 1 for behaviour.
- Tool count: 3 to 15 scores best, 16 to 25 is heavy, 26 or more too many.

A failed build keeps a server out of search. Making a release:
[Glama's guide](https://glama.ai/blog/2026-03-15-how-to-make-a-release).

## mcprush's score

- [Publisher docs](https://mcprush.com/docs): listing, claiming, badge, daily
  rescan, 48-hour review target, grades A 90, B 80, C 70, D 60.
- [Trust page](https://mcprush.com/trust) and the
  [checker's methodology](https://github.com/illia-haidar/mcptrustchecker/blob/main/docs/methodology.md)
  (stored copy, 2026-10-11): starts at 100 and subtracts; categories cover hidden
  characters, injection wording, capability, flows across tools, supply chain and
  source. A confirmed critical finding caps the grade at F.

It is a security grade. The skill deliberately records what it measures and not
how each rule matches: the answer to a finding is to fix the server.

## Official registry

[Package types](https://modelcontextprotocol.io/registry/package-types.md) and
[GitHub Actions](https://modelcontextprotocol.io/registry/github-actions.md)
(stored copy, 2026-10-28). Name pattern and the 100-character description limit
come from the
[2025-12-11 schema](https://static.modelcontextprotocol.io/schemas/2025-12-11/server.schema.json).
The official workflow downloads the latest `mcp-publisher` unverified; the skill
pins it and checks its hash, because the job holds an OIDC identity.

## Other directories

| Directory | Source | Confidence |
|---|---|---|
| Smithery | [publish docs](https://www.smithery.ai/docs/build/publish.md) | official; its score's criteria are not published there |
| Docker MCP Catalog | [CONTRIBUTING](https://raw.githubusercontent.com/docker/mcp-registry/main/CONTRIBUTING.md) (stored copy, 2026-11-25) | official |
| Claude connectors directory | [checklist](https://claude.com/docs/connectors/building/review-criteria.md) (stored copy, 2026-10-23) | official |
| Glama, Smithery, mcp.so in practice | [one author's account](https://dev.to/kfuras/glama-clones-your-repo-smithery-proxies-your-http-mcpso-wants-a-markdown-line-18f5) | one person's afternoon; used only for "the start command cannot be a URL" |

## Tool design and security

- [Writing tools for agents](https://www.anthropic.com/engineering/writing-tools-for-agents):
  consolidate steps, return high-signal fields, bound answers, errors that say the
  fix, test with real multi-step tasks.
- [MCP security best practices](https://modelcontextprotocol.io/specification/2026-07-28/basic/security_best_practices.md)
  (stored copy, 2026-10-28) and the
  [OWASP cheat sheet](https://cheatsheetseries.owasp.org/cheatsheets/MCP_Security_Cheat_Sheet).

## Open points

- PulseMCP and mcp.so: submission rules not confirmed (PulseMCP's page could not
  be read).
- Smithery: no official list of what its quality score measures.
- Glama's licence and maintenance grades: labels seen, criteria not found.
- The skill has not yet been used on a second server; what it misses there should
  come back into Step 4.
