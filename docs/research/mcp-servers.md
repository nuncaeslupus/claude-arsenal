# MCP servers: design, directories and badges

The evidence behind the `tool-server` skill. Looked up 2026-12-22 unless a line
says otherwise. Pages marked *stored copy* came from a cache with the date given,
so the live page may differ.

## Contents

- [What directories complained about](#what-directories-complained-about)
- [Second server](#second-server)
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

## Second server

[reelspec](https://github.com/nuncaeslupus/reelspec) 0.7.0, an MCP server that
wraps a CLI, audited 2026-12-22 before any of its tools had been reviewed. The
script gave 6 gaps in 18 checks. Calling the tools showed four things that the
skill did not ask for, and now does:

| Seen | Added to the skill |
|---|---|
| `render_still` refuses `t: 0`; the option helper drops it | valid edge values in Step 2; the CLI section |
| `describe` with `--help` returns the command's usage text | `--` before positional values |
| `validate_storyboard` quotes the text of a file that is no storyboard | parser errors must not quote the file |
| `get_schema` answers 236,621 characters | measure each answer |

The script had also passed all 11 output schemas, although each was the SDK's
wrapper around one string. That is now a NOTE.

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
Version rules (exact, final once published), remotes and moderation come from the
registry's own pages on versioning, remote servers and moderation policy.
The official workflow downloads the latest `mcp-publisher` unverified; the skill
pins it and checks its hash, because the job holds an OIDC identity.

## Other directories

*Live* means the page was opened in a browser on 2026-12-22.

| Directory | Source | What it says |
|---|---|---|
| PulseMCP | `pulsemcp.com/submit`, live | submissions and changes paused; publish to the official registry |
| mcp.so | `mcp.so/submit`, live | one-time payment, two paid tiers; whether a free queue exists is not shown |
| Smithery | site notice, live | hosting, API and publishing ended 2026-10-31; a curated directory remains |
| Glama | the drawspec listing, live | scores on the main page; claiming is under **Admin** |
| GitHub MCP Registry | staff answer, 2026-05-19 | curated; the official registry first |
| Claude connectors | [checklist](https://claude.com/docs/connectors/building/review-criteria.md) (stored copy, 2026-10-23) | remote servers only; `.mcpb` listings deprecated |
| Claude plugins | [submit a plugin](https://claude.com/docs/plugins/submit.md) (stored copy, 2026-10-19) | from a GitHub repository; each version is scanned |
| ChatGPT and Codex | [app review](https://developers.openai.com/plugins/deploy/app-review.md) (stored copy, 2026-12-21) | public endpoint, three hints per tool, identity check |
| Cursor | [plugin reference](https://cursor.com/docs/reference/plugins.md) and [marketplace security](https://cursor.com/help/security-and-privacy/marketplace-security.md) (stored copies, 2026-12-21 and 2026-12-20; both redirect to `docs.grok.com`) | plugins only, manual review of every update |
| Docker MCP Catalog | [CONTRIBUTING](https://raw.githubusercontent.com/docker/mcp-registry/main/CONTRIBUTING.md) (stored copy, 2026-11-25) | pull request; no GPL |

A cached copy of Smithery's publishing guide still described a route that had
closed, which is why the skill tells the session to open the live page. That a
start command cannot be a URL on Glama comes from
[one author's account](https://dev.to/kfuras/glama-clones-your-repo-smithery-proxies-your-http-mcpso-wants-a-markdown-line-18f5).

## Tool design and security

- [Writing tools for agents](https://www.anthropic.com/engineering/writing-tools-for-agents):
  consolidate steps, return high-signal fields, bound answers, errors that say the
  fix, test with real multi-step tasks.
- [MCP security best practices](https://modelcontextprotocol.io/specification/2026-07-28/basic/security_best_practices.md)
  (stored copy, 2026-10-28) and the
  [OWASP cheat sheet](https://cheatsheetseries.owasp.org/cheatsheets/MCP_Security_Cheat_Sheet).

## Open points

- Claude Code is reported to cut tool descriptions and server instructions at
  about 2,048 characters. Seen only in the titles of mirrored issue reports, not
  in its documentation, so the skill does not state it.
- The ChatGPT, Cursor and Claude routes were read, not tried.
- Glama's licence and maintenance grades: labels seen, criteria not found.
