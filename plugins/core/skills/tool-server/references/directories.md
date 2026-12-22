# Directories

Load before the first listing, when writing the registry job, or when claiming a
listing. These sites change often: open the linked page before relying on a step.

## Contents

- [Which ones](#which-ones)
- [Official MCP Registry](#official-mcp-registry)
- [Glama](#glama)
- [mcprush](#mcprush)
- [Others](#others)

## Which ones

| Directory | Suits | Badge |
|---|---|---|
| Official MCP Registry | every server; others read from it | none |
| Glama | open-source servers that start with no credentials | score |
| mcprush | npm, PyPI or GitHub packages | score |
| Smithery | remote servers, or a local `.mcpb` bundle | not checked |
| Docker MCP Catalog | servers with a Dockerfile and a permissive licence | none found |
| Claude connectors directory | remote servers for your own service | none found |

## Official MCP Registry

Docs: `modelcontextprotocol.io/registry`. In preview, so formats may change.

`server.json` holds the name (`io.github.OWNER/yourproject`), a description of at
most 100 characters, the version, and the packages. The registry proves that the
package is yours by finding that name inside the **published** package:

| Package | Where the name goes |
|---|---|
| PyPI, NuGet | `mcp-name: io.github.OWNER/yourproject` in the README; an HTML comment works |
| Cargo | the same line as visible text; crates.io strips comments |
| npm | `"mcpName"` in `package.json` |
| Docker | `LABEL io.modelcontextprotocol.server.name="..."` |
| MCPB | no marker; the URL contains `mcp`, and `fileSha256` is set |

Put nothing directly after the name, not even a full stop, or it does not match.

Publish from CI after the package upload. OIDC needs no secret for `io.github.*`
names. Pin the publisher and check its hash, since it runs with that identity:

```yaml
  mcp-registry:
    needs: [publish]
    runs-on: ubuntu-latest
    permissions:
      id-token: write
      contents: read
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
      - env:
          VERSION: <release tag>
          SHA256: <hash of that release's file>
        run: |
          curl -fsSLo p.tgz "https://github.com/modelcontextprotocol/registry/releases/download/${VERSION}/mcp-publisher_linux_amd64.tar.gz"
          echo "${SHA256}  p.tgz" | sha256sum -c -
          tar xzf p.tgz mcp-publisher
      - run: ./mcp-publisher login github-oidc
      - run: ./mcp-publisher publish
```

Add a test that `server.json`'s versions equal the package's. "Package
validation failed" means that the package is not up yet or lacks the marker.

## Glama

Methodology: `glama.ai/mcp/methodology`. It often imports a public repository by
itself; look for the listing first.

1. Commit `glama.json` naming the maintainers' GitHub logins:
   `{"$schema": "https://glama.ai/mcp/schemas/server.json", "maintainers": ["OWNER"]}`.
2. Owner: claim the server from the listing's **Score** tab.
3. Owner: in `/admin/dockerfile`, fill in the build steps and the start command,
   press **Deploy**, then **Make Release** once the test passes. Glama writes its
   own Dockerfile from this form; the repository's one is a reference.
4. Read the score page, fix, release, deploy again.

The start command must launch a local stdio server; a URL is refused. The build
has no database or secrets, so the server must list its tools without them. A
failed build removes the server from search.

```markdown
[![yourproject MCP server](https://glama.ai/mcp/servers/OWNER/REPO/badges/score.svg)](https://glama.ai/mcp/servers/OWNER/REPO)
```

## mcprush

Docs: `mcprush.com/docs`. The badge shows a security grade, not description
quality: 0 to 100, where A is 90 or more, B 80, C 70, D 60. An open-source
checker scans the published package and source for hidden characters, text that
steers the model, risky combinations of abilities, vulnerable dependencies and
embedded secrets. One confirmed critical finding caps the grade at F.

1. Search for the server. If it is there, use **Claim this server**; otherwise
   create a listing. The two give different tokens.
2. Prove ownership, for instance with `.well-known/mcprush.com-claim.txt` on the
   default branch. Remove the file once the approval email arrives.
3. Copy the badge from **Get badge**. It uses the listing's id, so it survives a
   rename.
4. After a fix, ask for a rescan under **Manage → Security**, once a day.

A person reviews each new listing, with a 48-hour target. A description that tells
the model to do more than the tool does is rejected with no appeal.

## Others

- **Smithery** (`smithery.ai/docs/build/publish`): a public HTTPS address with
  Streamable HTTP, or a local `.mcpb` bundle. A server needing login answers 401,
  not 403. If its scan fails, serve `/.well-known/mcp/server-card.json`.
- **Docker MCP Catalog** (`github.com/docker/mcp-registry`): a pull request with
  `server.yaml`, reviewed by Docker. GPL licences are not accepted. Add
  `tools.json` if the server cannot list tools unconfigured.
- **Claude connectors directory** (`claude.com/docs/connectors/building`): remote
  servers. Needs a `title` and hints on every tool, separate read and write tools,
  names of 64 characters or fewer, test credentials and public documentation.
- **mcp.so, PulseMCP and similar lists**: no published criteria were confirmed.
  Check whether they already show the registry entry before submitting by hand.
