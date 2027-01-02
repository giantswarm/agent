[![CircleCI](https://dl.circleci.com/status-badge/img/gh/giantswarm/agent/tree/main.svg?style=svg)](https://dl.circleci.com/status-badge/redirect/gh/giantswarm/agent/tree/main)

# agent chart

The generic Helm chart for creating [kagent](https://kagent.dev) agents on the
Giant Swarm Agent Platform. **One chart release = one agent**: the chart
renders the agent's `Agent` (`api.kagent.dev/v1alpha3` of kagent 2.0) with
its template inline (`spec.template.inline`: what the agent *is*: prompt,
model, skills, plugins, tools) and the platform `Harness` referenced by name
(`spec.harnessRef`: how it *runs*), the `EgressPolicy` of its own origins
when `agent.egress` lists any, and, unless the agent is chat-only, the
agent's own muster `RemoteMCPServer`, the carrier of its toolset.

The design: one release of this chart per agent, with the agent's own muster
`RemoteMCPServer` carrying its toolset. Charts 1.x and 2.x target the kagent API v2
shape, where how an agent runs is a separate `Harness` the agent references.

## What the chart does — and deliberately does not — render

The chart renders, in the release namespace and named after the agent:

- the **`Agent`**: `spec.template.inline` carries the description, the system
  prompt, the `ModelConfig` by name, the skills and plugins (immutable
  sources) and the tool bindings; `spec.harnessRef`
  names the Harness that runs it (`agent.harness`, default `kagent`). The
  object carries the annotations `ui.giantswarm.io/display-name` and
  `ui.giantswarm.io/icon-url` the Dev Portal reads. No admission label: the
  Agent selects its Harness, the Harness admits nothing;
- the **`RemoteMCPServer`** pointing at muster's MCP endpoint (`muster.url`),
  `STREAMABLE_HTTP`, with the agent's toolset as the static `X-Muster-Toolset`
  header and the label `kagent.dev/discovery: disabled` (muster is an OAuth
  resource server; the controller has no user token to discover tools with).
  Never an `Authorization` header: the Harness propagates the signed-in
  person's token, and a static header would override it. The Agent's template
  binds this server. Not rendered for a chat-only agent (`tools: ["preset:none"]`)
  or with `muster.enabled: false`.

It never touches:

- the **`Harness`** — platform-owned (rendered by the agent-platform
  connectivity chart); it decides the runtime image, the token propagation,
  the Substrate worker pool, capacity and placement. An Agent whose Harness
  does not exist in its namespace reports `ResolvedRefs=False` and never
  becomes Ready;
- **`ModelConfig`** CRs and the `Secret`s they reference (LLM credentials) —
  platform-owned, provisioned per tenant namespace. The chart wires the agent
  to one **by name** (`modelConfig.name`, no default). The namespace's
  default model is the ModelConfig annotated
  `agent-platform.giantswarm.io/is-default-model-config: "true"`; the chart
  looks nothing up, so name it (or another ModelConfig) explicitly. Empty
  renders no `spec.template.inline.modelConfig`, and the Agent is not Ready until
  something sets one.

## Usage

Install with whatever you already use for Helm charts (Argo CD, Flux
`HelmRelease`, `helm install`). A minimal values file yields a working agent:

```yaml
modelConfig:
  name: claude-sonnet                 # a ModelConfig in the agent's namespace

agent:
  displayName: "SRE Assistant"        # Unicode, becomes the ui.giantswarm.io/display-name annotation
  description: Helps the SRE team triage incidents.
  systemMessage: |
    You are an SRE assistant. Be concise.

skills:
  - name: sre-runbooks
    git:
      url: https://github.com/example/agent-skills
      commit: 0123456789abcdef0123456789abcdef01234567   # a full commit id, never a branch
    path: sre-runbooks

labels:
  giantswarm.io/owner: sre-team
```

The technical resource name defaults to the Helm release name.

### Tools

`tools` is the list of tools the agent is composed with. Left out, it is
`preset:default`, the preset the agent-platform chart defines for an agent that
chooses none. A list you write replaces that default, and the chart adds nothing
to it. An item is a selector or a one-key object giving it an approval setting
(`Allow`, `Ask` or `Block`, case-sensitive); `toolApproval` is the setting of
every listed tool without its own.

```yaml
tools:                                       # 1 to 128 items; unlisted tools are invisible
  - preset:agent-platform                    # a preset muster knows (built in: read-only, none, full)
  - workflow:incident-triage                 # one workflow
  - server:pagerduty                         # every tool of one MCP server; the connector's settings apply
  - server:github: Ask                       # every GitHub tool asks, new ones too
  - tool:x_github_merge_pull_request: Allow  # holds over the connector's Ask only with a grant
  - tool:x_github_delete_repository: Block   # hidden from the agent
toolApproval: Ask                            # optional
```

- The selectors render as the static `X-Muster-Toolset` header on the agent's
  `RemoteMCPServer` (`spec.headersFrom`, joined by `,`); muster resolves it on
  every request, so the agent's meta-tools list and call only what the list
  selects.
- Exactly `["preset:none"]` renders **no** `RemoteMCPServer` and no muster
  binding: a chat-only agent. `["preset:full"]` is everything the gateway
  exposes to the invoking human.
- The settings and `toolApproval` render as the header `X-Muster-Tool-Approval`,
  which muster applies where no Session binding carries settings (it only
  tightens). agent-manager binds them, with grants, to every Session it starts;
  only those bindings hold whatever the runtime does.
- The render fails for an empty list or `null`, more than 128 items or 8192
  bytes (define a preset), a duplicate selector, `preset:none` beside other
  entries or with a setting or `toolApproval`, the reserved `toolset:<name>`,
  and any setting but `Allow`, `Ask` or `Block`.
- An `Allow` over a connector's `Ask` needs a grant by a connector admin
  through agent-manager's `set_agent_approval`; without it the `Ask` stays.
- Composition, not authorization: the human's identity and the backends' own
  authorization remain the boundary. The agent gets no wider access of its own.

`muster.tools` narrows the binding to a subset of muster's *meta-tools*
(`list_tools`, `call_tool`, ...), not the tools behind the gateway — a toolset
is the way to narrow those. A Harness enforces a partial selection only when
it can discover the server's tools; with discovery off (the default) it may
expose the whole server and report a warning in the Agent's
`status.warnings`.

### Skills are pinned

A skill source is immutable: a git repository at a full 40- or 64-hex commit
id, or an image at a `@sha256:` digest. A branch, a tag, a short SHA or an
image tag fails `helm template` with a message naming the field — the same
rule the `Agent` CRD enforces at admission, applied where the values are
written. The agent-creation flows (agent-manager, the Dev Portal) resolve
the branch a skill is picked from to its head commit and re-pin on request;
the chart itself carries no branch.

### Plugins

A plugin is a package pinned to one immutable source, like a skill, with the
names of the skills to enable from it:

```yaml
plugins:
  - git:
      url: https://github.com/agentplugins/agent-plugins-example.git
      commit: 5f3f5084a821aefa792e79500dd8f0462ab83473
    skills: [migrate-agent-plugin]
  - oci: registry.example.io/plugins/sre@sha256:<digest>
    path: bundles/sre
    skills: [k8s]
```

Rendered into `spec.template.inline.plugins[]` as `{source: {git | oci, path},
skills}`. The schema refuses an entry without a source, with two sources or
with a mutable source. A skill name is enabled once across `skills[]` and
every plugin's selection.

The format is decided by the manifest in the plugin's directory. A root
`plugin.json` makes it an Agent Plugins package. A `.claude-plugin/plugin.json`
alone makes it a Claude Code format plugin. A package with both manifests is
Agent Plugins on every Harness. Which parts load depends on the Harness:

| Part | `kagent` | `claude` | `codex` | omp |
|---|---|---|---|---|
| Selected skills of an Agent Plugins package | yes | yes | yes | yes |
| A Claude Code format plugin, whole: its skills, hooks, commands and subagents | refused | yes | refused | refused |
| `mcp.json` servers | yes, within the agent's egress | ignored | ignored | ignored |

- `skills` selects from an Agent Plugins package; an empty or missing
  selection enables none of its skills. A Claude Code format plugin needs no
  selection: on `claude` it loads whole and the selection is ignored.
- Do not rely on a plugin's `mcp.json`. Only `kagent` starts those servers
  ([kagent-dev/kagent#3388](https://github.com/kagent-dev/kagent/issues/3388)).
  A server an agent needs on every Harness is a muster registration, bound
  through `muster.tools`.
- Claude Code does not read the Agent Plugins format. On `claude` the
  Harness copies the selected skills into a Claude Code format plugin it
  generates; a package's `mcp.json` is not part of it.
- `kagent`, `codex` and omp read the Agent Plugins format only, so they
  refuse a Claude Code format plugin. agent-manager refuses a git source at
  write time (`create_agent`, `validate_agent` and `update_agent`, a Harness
  change included): on `codex`, on `kagent` from agent-manager 2.8.0, and on
  omp from agent-manager 2.15.0. An OCI source is judged at the
  golden boot: the Agent stays `Ready=False` with reason
  `ActorTemplateRetrying`, and its message names the format.
- The fix in both cases is a root `plugin.json` (the
  [Agent Plugins](https://agent-plugins.org) manifest) beside the
  `.claude-plugin/plugin.json`. The package is then Agent Plugins everywhere:
  its selected skills load on every Harness, and its hooks, commands and
  subagents load on none, `claude` included.

### Subagents

A Shared subagent is another `AgentTemplate` of the agent's namespace, bound
through `extraTools` and compiled into the agent's own runtime:

```yaml
extraTools:
  - subAgent:
      name: code-cleaner
      description: Narrowly scoped Go chores the caller describes.
      templateRef:
        name: code-cleaner
```

What a Shared subagent can carry depends on the Harness:

| Subagent | `kagent` | `claude` | `codex` | omp |
|---|---|---|---|---|
| Prompt and model | yes | yes | yes | yes |
| Its own skills | yes | refused ([kagent-dev/kagent#3386](https://github.com/kagent-dev/kagent/issues/3386)) | refused (#3386) | yes |
| Its own MCP tools | yes | refused (#3386) | refused, until Codex lets a role reduce inherited MCP servers ([openai/codex#20135](https://github.com/openai/codex/issues/20135)) | refused, until omp scopes MCP tools per subagent ([can1357/oh-my-pi#8599](https://github.com/can1357/oh-my-pi/issues/8599)) |
| A subagent of its own (nested) | refused | refused | refused | refused |

- This is the kagent line from 1.28.0. Before it, a `kagent` subagent on an
  Anthropic ModelConfig was never called (the runtime sent the subagent tool
  without its arguments, [kagent-dev/kagent#3387](https://github.com/kagent-dev/kagent/issues/3387)),
  and omp refused every subagent.
- A refusal is the Agent's `Compatible=False` condition, with the reason in
  its message; nothing reaches the runtime.
- agent-manager refuses every `extraTools` entry on a coding Harness
  (`claude`, `codex`, omp), so a subagent binding there is set through the
  chart's values directly.

### Private skill repositories

One chart value covers every private git skill and git plugin of an agent
whose git sources are on one host; authors do not pick a credential per skill:

```yaml
skillsGitAuthSecretRef:
  name: kagent-skills-token   # a Secret in the agent's namespace, key `token`
```

When set, every `skills[]` and `plugins[]` entry with `git` renders
`source.git.credentialRef: {name, key: token}`; OCI sources are unchanged.
Every git skill and plugin then needs an `https://` URL: the CRD refuses a
credential on any other source and the chart fails the render first, naming
the entry.

An agent with git sources on several hosts names one Secret per host instead.
Each credential reaches only the sources on its host, and a source on any other
host is fetched anonymously:

```yaml
skillsGitAuthSecretRefs:
  - host: github.com
    name: kagent-skills-token
  - host: git.example.com:9443   # the port unless it is 443
    name: gitlab-skills-token
```

On GitLab a source's URL ends in `.git`: GitLab redirects a clone of the project URL
without it, and the agent's egress is limited to the path of the source, so the
agent would never get ready.

The two values are refused together, and so are two entries for one host. The
platform side of the contract (the egress gateway, the credential provider,
agent-manager's minted Secret) is agent-platform's
[Private skill repositories](https://github.com/giantswarm/agent-platform#the-kagent-line)
(under "The kagent line").

- **Who provisions it, where.** The tenant, in the agent's namespace (on the
  platform: the `kagent` namespace, where the agents are compiled), labelled
  `ui.giantswarm.io/agent-skills-git-auth: "true"` so the Dev Portal offers it;
  or agent-manager, which mints and refreshes `agent-manager-skills-token` from
  its skills GitHub App when the installation turns that on. The chart never
  creates it.
- **Shape.** The key `token` holds `base64("<username>:<token>")` — on GitHub
  `x-access-token:<token>`, a fine-grained PAT or App installation token with
  read access to the repositories; on GitLab `oauth2:<token>`, a project, group
  or personal access token with `read_repository` — the value the egress gateway sends as
  `Authorization: Basic`.
- **One credential per host.** It goes with every request to that host,
  public repositories included; two Secrets for one host in an agent are
  refused.
- **Rotation.** Replace the Secret's contents, never its name. The egress
  gateway reads the Secret on every fetch, so a new token needs no restart; a
  new name is an edit of every referencing agent and a new revision of each.
- **Where the token is visible.** In the Secret, to whoever may read Secrets in
  its namespace, and to the platform's credential provider and egress gateway,
  which send it to the source's host over TLS. Not in the `Agent`, the
  actor's environment (it holds a placeholder) or the snapshots.

What an author sees when it goes wrong (the Agent's conditions, see
[Readiness](#readiness)):

| Symptom | Cause |
|---|---|
| `Ready=False` `ActorTemplateRetrying` quoting the git fetch's failure, retried with a backoff for as long as the Agent exists | the Secret is missing, the token is wrong or lacks read access, or the namespace has no credential-provider policy (`atespace "ate-golden" is not permitted to resolve secrets`) |
| `Compatible=False` `UnsupportedConfiguration` (`conflicting credentials for <host> header authorization`) | two credentials for one host |

The field needs the kagent line 1.1.0 or later (giantswarm/kagent-upstream, the
platform's line), where the egress gateway injects the credential.

### What an agent can reach

An agent runs in a sandbox with no network of its own: every outbound
connection leaves through the platform's egress gateway, which allows a
destination only when the agent's revision or its `egress` list names it. An
agent reaches by default:

- its **model** (the `ModelConfig` named by `modelConfig.name`);
- its **MCP servers**, muster included (`muster.url`), so a muster toolset
  needs no entry;
- the sources of its **skills and plugins** (`skills[]`, `plugins[]`) and the
  platform's telemetry.

Nothing else. The platform adds these destinations when it compiles the agent,
so none of them goes into `agent.egress`.

**Adding a host.** List the origin in `agent.egress`, or the same list wherever
the agent is edited: the `egress` argument of agent-manager's `create_agent`
and `update_agent`, "Extra egress origins" in the Dev Portal's agent form. The
chart renders the list as the `EgressPolicy` `<agent>-egress` in the
agent's namespace, which the Agent references in `spec.egressPolicyRefs`
after `agent.egressPolicyRefs` (which then takes at most 15 names):

```yaml
agent:
  egress:
    - https://github.com:443
    - https://*.githubusercontent.com   # raw.githubusercontent.com, one label
    - tls://orders-db.example.com:5432  # TLS passthrough, port required
```

- An origin is `http(s)://<host>[:<port>]` or `tls://<host>:<port>`, with
  **no path**. A path, a query, a bare host name or a `tls://` entry without a
  port fails the render, naming the entry.
- A `tls://` origin is TLS that the egress gateway forwards without decrypting
  it, matched on the SNI server name: a database or message broker that speaks
  TLS from its first byte. The client must send SNI. A protocol that upgrades
  to TLS after a cleartext exchange (STARTTLS, PostgreSQL's
  SSLRequest unless the client sets `sslnegotiation=direct`) does not pass. One host and port takes one protocol: an Agent with
  a `tls://` and an `http(s)://` entry for the same host and port reports
  `Compatible=False` and never becomes Ready.
- The host may start with `*.`, which matches exactly one label, and needs two
  labels under it: `https://*.githubusercontent.com` is valid,
  `https://*.com` and `https://*` are not. No entry opens a whole top-level
  domain or every host.
- At most 64 origins of at most 270 characters each, none twice.
- Anyone who may edit the agent may set its egress: the list is part of the
  agent's own spec, not a separate approval.
- An agent on a coding Harness (a runtime other than `kagent`) gets its origins
  from the platform's per-Harness list, which agent-manager writes into
  `agent.egress`; another origin is refused there. agent-manager also sets
  `agent.platformPrompt.egressNote`, and the chart appends a `## Network
  access (set by the platform)` section to the system prompt that names those
  origins and tells the agent that a refusal is policy, not an outage. The
  section is the chart's, not part of `agent.systemMessage`: a chart release
  updates its wording on every agent. A note found inside `systemMessage` (a
  line that is the heading, and the paragraph after it) is replaced by the
  chart's, with or without the flag, so values that still carry one render the
  current note once. `extraAgentSpec.systemPrompt` replaces the whole prompt,
  the note included.

**Picking an EgressPolicy.** A tenant's admins can bundle origins, and the
credential header the gateway adds to them, into an `EgressPolicy` in the
namespace (`kubectl -n <namespace> get egresspolicies.api.kagent.dev`). An
agent picks one by name in `agent.egressPolicyRefs`, beside its own
`agent.egress`; the chart renders the names into the Agent's
`spec.egressPolicyRefs` and copies none of the policy's rules:

```yaml
agent:
  egressPolicyRefs:
    - github
    - go-modules
  egress:
    - https://orders.example.com   # typed origins still work next to them
```

- At most 16 names, each a resource name, none twice; the schema refuses
  anything else, naming the entry.
- The policy is read where it lives: an origin added to it reaches every agent
  that picks it from that agent's next Session, with no upgrade of the agent's
  release. The Agent recompiles on the change and reports `Ready=False` until
  its new revision is ready.
- A name with no EgressPolicy in the namespace blocks the whole Agent:
  `ResolvedRefs=False` with `resolve EgressPolicy "<namespace>/<name>": not
  found`, and it is not Ready until the policy exists or the ref is removed.
- An agent on a coding Harness reaches only its Harness's platform list:
  agent-manager refuses a ref there.

**What a denial looks like.** The platform answers a refused request, so it
reads like an outage, not a policy:

| Traffic | What the agent sees |
|---|---|
| HTTP or HTTPS to an origin not listed | an HTTP `403` with a body that starts `actor egress policy denied` (or `egress denied`) |
| any other TCP (SSH, a database, a message queue) | the connection is closed without a reply, which clients report as a reset or an EOF |
| DNS | answered for any name, listed or not, so a name that resolves does not mean it can be reached |

A `403` or a reset on a host the agent should reach is a missing origin: add
it and the next revision of the agent has it.

**Traffic kinds.** HTTP(S) and TLS passthrough can be allowed, by origin as
above. Raw TCP has no field in the chart yet; it follows once the
platform ships it.

### Readiness

The Agent reports its own readiness on the Harness it names:

```bash
kubectl -n <namespace> get agent.api.kagent.dev <name> -o jsonpath='{.status}'
```

Conditions `Accepted`, `ResolvedRefs`, `Compatible` and `Ready`, with
`desiredRevision` against `latestSuccessfulRevision` and `warnings`.
`ResolvedRefs=False` naming the Harness means `agent.harness` names a Harness
that does not exist in the agent's namespace.

### Values

See the [chart values reference](helm/agent/README.md) for all available values
and their defaults. It is generated from `helm/agent/values.yaml`: after a
values change, `make helm-docs` (or `pre-commit run helm-docs --all-files`)
regenerates it exactly as CI does.

`values.schema.json` encodes the curated contract (`additionalProperties:
false`), so bad values (including every 0.x value that has no place in 2.x)
fail with a legible error before anything hits the cluster.

Upgrades are values changes plus a re-apply; uninstalling the release removes
the agent. Pin the chart version for reproducibility.

## Migrating from 3.x

Chart 4.0 renders the `Agent` of kagent 2.0 (the kagent line on upstream
v1.0.1): the same `api.kagent.dev/v1alpha3` group and version, with the
template under `spec.template.inline` instead of directly under
`spec.template`, and no `spec.egress`. kagent 2.0 refuses the 3.x shape, so
the chart installs only with kagent 2.0, and a 3.x release keeps rendering only
while kagent is on 1.x. Value by value:

| 3.x value | 4.x | What changed |
|---|---|---|
| `agent.egress` | unchanged | rendered as the `EgressPolicy` `<agent>-egress`, listed last in `spec.egressPolicyRefs`, instead of `spec.egress`; `agent.egressPolicyRefs` then takes at most 15 names and may not name `<agent>-egress` |
| `extraAgentSpec` | unchanged | deep-merges into `spec.template.inline` |
| `toolset` | **removed**, use `tools` | the same selectors, each once, and `preset:none` only alone and without `toolApproval`; a `null` list is left out |
| `tools` unset | `["preset:default"]` | an agent that chose no tools gets the platform's default preset instead of everything the gateway exposes; write `["preset:full"]` to keep that. `null`, which 3.x rendered as everything too, fails the render. The agent-platform release must define the preset `default`: muster refuses the calls of an agent with an unknown preset |
| `default` | **renamed** to `toolApproval` | the same settings and the same header; remove it beside `["preset:none"]`, where 3.x ignored it |
| `context` | **removed**, delete the whole block | it rendered nothing; compaction is the platform Harness's. The schema refuses it, so a release that still carries it fails its upgrade |
| everything else | unchanged | the template fields move under `spec.template.inline` |

```diff
-toolset:
+tools:
   - server:github
-default: Ask
+toolApproval: Ask
```

The schema refuses the removed names, so a release that still carries `toolset`,
`default` or `context` fails its 4.0 render and keeps its current revision. The
templates refuse `toolset` and `default` too, for a HelmRelease that skips the
schema. Chart 2.x does not know `tools`: change the values together with the
chart version.

Upgrading by hand, export the release's values (`helm get values <release> -o
yaml`), remove `null` lists and `context`, rename the keys in the file, remove
repeated selectors and `preset:none` beside others (it selected nothing there),
and run `helm upgrade --reset-values -f <file>`. `--reuse-values` and `--reset-then-reuse-values` bring the removed keys
back.

A 2.x release can go to 4.x in one step: apply [the 3.x changes](#migrating-from-2x)
too, with `toolApproval: Ask` where they say `default: Ask` (nothing beside
`["preset:none"]`), and remove `kagent` and `context`.

Going back to 3.x needs the 3.x values again, since that chart refuses
`toolApproval`, and kagent 1.x with the database and objects from before its
upgrade ([agent-platform's upgrade notes](https://github.com/giantswarm/agent-platform/blob/main/UPGRADE.md)). Keep the preset `default` in muster until no
agent names it and the sessions started with it have ended.

kagent's 1.x to 2.0 conversion moves each stored Agent's template under
`spec.template.inline` and turns its `spec.egress` into an `EgressPolicy` named
`<agent>-egress`, the name this chart renders, so the first 4.x upgrade of a
release takes that policy over instead of leaving a second one behind.

## Migrating from 2.x

Chart 3.0 drops the default of `modelConfig.name` (it was
`default-model-config`, a ModelConfig installations no longer ship). Unset, the
Agent renders without a model and is not Ready. Set it to the
namespace's default model, the ModelConfig annotated
`agent-platform.giantswarm.io/is-default-model-config: "true"`
(`kubectl get modelconfigs -n <namespace> -o jsonpath='{.items[?(@.metadata.annotations.agent-platform\.giantswarm\.io/is-default-model-config=="true")].metadata.name}'`),
or to any other ModelConfig in the namespace. A release that already sets
`modelConfig.name` upgrades unchanged.

Chart 3.0 also removes `muster.requireApproval`, in the schema and the
templates (also with schema validation skipped): a 2.x release still carrying
it fails its 3.0 render and stays on its 2.x revision until its values change.
Replace `true` with `default: Ask` (muster asks a person before every tool
call, where kagent's flag paused the agent), never just delete it; `false` is
dropped. A release that also sets `tools` settings or `default` never rendered
before: choose its settings by hand.

```diff
 muster:
-  requireApproval: true
+default: Ask
```

agent-manager's `migrate` (run by the Agent Platform upgrade to the 3.x line)
does both rewrites before it moves a namespace's chart source: `requireApproval:
true` becomes `default: Ask` (only where the muster binding renders), and an
unset `modelConfig.name` is written as `default-model-config`. Releases in
organization namespaces that migrate manages are rewritten the same way. A
GitOps-owned release gets the change as a diff in the report; apply it together
with the move of the source's range to 3.x. A release with `spec.valuesFrom` or
one whose source migrate cannot move is reported, never written. Readiness is
reported through the ready mark the operator waits for (with the release's UID
and generation).

## Migrating from 1.x

Chart 2.0 renders the kagent API that ships the `Agent` kind
(`api.kagent.dev/v1alpha3`, kagent-dev/kagent#2952): one `Agent` named after
the release, the template inline under `spec.template`, the Harness by name in
`spec.harnessRef`, plus the per-agent `RemoteMCPServer` in the new group. No
`kagent.dev/v1alpha3 AgentTemplate` is rendered, and the admission label is
gone with `Harness.spec.allowedAgentTemplates`. The chart installs only on a
platform that serves `api.kagent.dev`; an upgrade of a 1.x release replaces
the `AgentTemplate` with an `Agent` of the same name. The values contract is
the 1.x one plus `plugins`:

| 1.x value | 2.x | What changed |
|---|---|---|
| `agent.harness` | same name, default `kagent` | now `spec.harnessRef.name`, a reference the Agent resolves in its namespace; the label `agent-platform.giantswarm.io/harness` is no longer rendered and no Harness selector is involved |
| `agent.name`, `agent.displayName`, `agent.description`, `agent.iconUrl`, `agent.systemMessage`, `modelConfig.name`, `skills`, `skillsGitAuthSecretRef`, `muster.*`, `toolset` | unchanged | the template fields move under `spec.template`; the annotations stay on the object |
| — | `plugins[]` (new, empty) | `{git \| oci, path, skills[]}` entries rendered into `spec.template.plugins[]`; same pinning rules and credential as `skills` |
| `extraTools` | same list | a sub-agent binding is `{subAgent: {name, description, templateRef}}` instead of `{agent: {...}}` |
| `extraAgentSpec` | unchanged | deep-merges into `spec.template` only, never into `spec.harnessRef` |
| `labels` | unchanged | an extra `agent-platform.giantswarm.io/harness` label is rendered as given and means nothing to the platform |
| `context.compaction` | unchanged | still accepted, still renders nothing |

## Migrating from 0.x

Chart 1.0 renders the kagent API v2 shape (`kagent.dev/v1alpha3`): an
`AgentTemplate` plus a per-agent `RemoteMCPServer` instead of a
`kagent.dev/v1alpha2 Agent`. It installs only on a platform that serves that
API, and the values contract changes with it. Value by value:

| 0.x value | 1.x | What changed |
|---|---|---|
| `agent.name`, `agent.displayName`, `agent.description`, `agent.systemMessage` | unchanged | `systemMessage` renders into `spec.systemPrompt`; the display name stays the `ui.giantswarm.io/display-name` annotation |
| `agent.iconUrl` | unchanged | rendered as the `ui.giantswarm.io/icon-url` annotation (the template has no icon field) |
| `agent.runtime` | **removed** | the Harness is the runtime; the platform Harness runs the Go ADK |
| — | `agent.harness` (new, default `kagent`) | the value of the admission label `agent-platform.giantswarm.io/harness` |
| `modelConfig.name` | unchanged | renders into `spec.modelConfig.name` |
| `skills.refs[]` (image references) | `skills[].{name, oci}` | a digest-pinned reference `<ref>@sha256:<digest>`; a tag is refused |
| `skills.gitRefs[]` (`{url, ref, path}`) | `skills[].{name, git: {url, commit}, path}` | a full commit id; a branch, tag or short SHA is refused; names are unique |
| `skills.gitAuthSecretRef` (`{name}`) | `skillsGitAuthSecretRef.name` (since 1.2) | a sibling of the `skills` list; one Secret (key `token`) rendered as `credentialRef` on every git skill; every git skill needs an https URL |
| `muster.enabled` | unchanged | gates the `RemoteMCPServer` and the binding |
| `muster.serverRef.*` | **removed** | the chart renders the agent's own `RemoteMCPServer`, named after the agent, in its namespace |
| `muster.allowedHeaders` | **removed** | the Harness propagates the caller's token |
| `muster.toolNames` | `muster.tools` | the binding's `tools` (muster's meta-tools) |
| `muster.stsWellKnownUri` | **removed** | the platform's dex-only trust model has no token exchange |
| — | `muster.url` (new) | muster's MCP endpoint; default `http://muster.agent-platform.svc.cluster.local:8090/mcp` |
| — | `muster.discovery.enabled` (new, default `false`) | `false` labels the server `kagent.dev/discovery: disabled` |
| `toolset` | unchanged | the header moves to the `RemoteMCPServer`'s `spec.headersFrom`; grammar and render failures unchanged |
| `extraTools` | same list, v1alpha3 entries | `{mcp: {server: {kind: RemoteMCPServer, name}, tools, requireApproval}}` or `{agent: {name, description, templateRef}}` instead of `{type: McpServer, mcpServer: {...}}` |
| `replicas`, `resources`, `nodeSelector`, `tolerations` | **removed** | capacity and placement are the Harness's worker pool — platform values |
| `labels` | unchanged | merged over the standard set on both objects |
| `annotations` | unchanged | merged next to the ui annotations on the `AgentTemplate` |
| `extraAgentSpec` | unchanged | deep-merges into the `AgentTemplate` spec (v1alpha3 fields) only — never into the `RemoteMCPServer` |

Every removed value is refused by the values schema, so a stale composer fails
the render instead of silently losing a field. The 0.x line lives on as chart
`0.x` (`release-v0.x`) for platforms that still run kagent 0.10.
