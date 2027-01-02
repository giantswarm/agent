{{/* vim: set filetype=mustache: */}}
{{/*
Expand the name of the chart.
*/}}
{{- define "name" -}}
{{- .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Technical name of the agent: the Agent and its RemoteMCPServer. Defaults to
the release name.
*/}}
{{- define "agent.name" -}}
{{- default .Release.Name .Values.agent.name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
The helm.sh/chart label: <name>-<version> as a valid label value. A label is at
most 63 characters and must end on an alphanumeric: Helm's `+` build metadata
(helm-controller appends the OCI digest to every chart version it installs,
`1.0.0+ed59d4befc7e`) becomes `_`, and after the cut every trailing `-`, `.`
and `_` goes — a branch build's long prerelease version
(`0.6.2-dev.<branch>.<date>.<time>.h<sha>+<digest>`) made the cut land on the
`_` once, and the apiserver rejected every object of the release.
*/}}
{{- define "chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimAll "-._" -}}
{{- end -}}

{{/*
The app.kubernetes.io/version label: the chart version made a valid label
value the same way (this chart has no image of its own; the chart version is
what identifies a release).
*/}}
{{- define "version" -}}
{{- .Chart.Version | replace "+" "_" | trunc 63 | trimAll "-._" -}}
{{- end -}}

{{/*
Common labels
*/}}
{{- define "labels.common" -}}
app: {{ include "name" . | quote }}
{{ include "labels.selector" . }}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
app.kubernetes.io/version: {{ include "version" . | quote }}
application.giantswarm.io/team: {{ index .Chart.Annotations "io.giantswarm.application.team" | quote }}
helm.sh/chart: {{ include "chart" . | quote }}
{{- end -}}

{{/*
Selector labels
*/}}
{{- define "labels.selector" -}}
app.kubernetes.io/name: {{ include "name" . | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end -}}

{{/*
Labels of every object the chart renders: the common set with .Values.labels
merged over it (the extra labels win).
*/}}
{{- define "agent.labels" -}}
{{- toYaml (mustMergeOverwrite (fromYaml (include "labels.common" .)) (deepCopy .Values.labels)) -}}
{{- end -}}

{{/*
Labels of the RemoteMCPServer: the shared set plus the discovery opt-out
kagent.dev/discovery=disabled unless muster.discovery.enabled is true. The
opt-out is the chart's decision, so it wins over an extra label of the same
name.
*/}}
{{- define "remotemcpserver.labels" -}}
{{- $labels := fromYaml (include "agent.labels" .) -}}
{{- if not .Values.muster.discovery.enabled -}}
{{- $_ := set $labels "kagent.dev/discovery" "disabled" -}}
{{- end -}}
{{- toYaml $labels -}}
{{- end -}}

{{/*
Annotations of the Agent: ui.giantswarm.io/display-name,
ui.giantswarm.io/icon-url and ui.giantswarm.io/tags from agent.displayName /
agent.iconUrl / agent.tags (when set), next to .Values.annotations. Those three
keys are refused in .Values.annotations, where they would skip the schema of
the agent.* values. Empty when there is nothing to render.
*/}}
{{- define "agent.annotations" -}}
{{- $reserved := dict "ui.giantswarm.io/display-name" "agent.displayName" "ui.giantswarm.io/icon-url" "agent.iconUrl" "ui.giantswarm.io/tags" "agent.tags" -}}
{{- range $key, $value := $reserved -}}
{{- if hasKey $.Values.annotations $key -}}
{{- fail (printf "annotations[%q] is set by the chart: use %s" $key $value) -}}
{{- end -}}
{{- end -}}
{{- $annotations := deepCopy .Values.annotations -}}
{{- with .Values.agent.displayName -}}
{{- $_ := set $annotations "ui.giantswarm.io/display-name" . -}}
{{- end -}}
{{- with .Values.agent.iconUrl -}}
{{- $_ := set $annotations "ui.giantswarm.io/icon-url" . -}}
{{- end -}}
{{- with .Values.agent.tags -}}
{{- $_ := set $annotations "ui.giantswarm.io/tags" (join "," .) -}}
{{- end -}}
{{- toYaml $annotations -}}
{{- end -}}

{{/*
Resolve and validate the agent's tool list, `tools` (selector strings or
one-key objects {selector: Allow|Ask|Block}). Prints the selectors, settings
stripped, as a JSON array. The settings and `toolApproval` render as the
X-Muster-Tool-Approval header (agent.tools.approvalHeader).

Selectors are preset:<name>, server:<name>, workflow:<name> or tool:<name>.
A missing (null) or empty list is refused so it can never mean full access;
more than 128 selectors is refused (define a preset instead); toolset:<name>
is reserved for shared toolsets; label: exists only inside presets. Refused
too: a duplicated selector and preset:none next to other entries or with a
setting (or `toolApproval`). The removed values `toolset`, `default` and
muster.requireApproval are refused whatever their value, also when the values
schema is skipped (HelmRelease disableSchemaValidation): ignoring one would
widen the agent's tools or drop an approval. Fails the render with the
offending value.
*/}}
{{- define "agent.tools.resolve" -}}
{{- if and (kindIs "map" .Values.muster) (hasKey .Values.muster "requireApproval") -}}
  {{- fail "muster.requireApproval was removed in agent chart 3.0: set toolApproval: Ask instead (muster asks a person before every tool call; agent-manager's migrate rewrites requireApproval: true to it). Remove the key, true or false" -}}
{{- end -}}
{{- if hasKey .Values "toolset" -}}
  {{- fail "toolset was removed in agent chart 4.0: rename it to tools, which takes the same selectors, each once and preset:none only alone. Remove a null toolset" -}}
{{- end -}}
{{- if hasKey .Values "default" -}}
  {{- fail "default was removed in agent chart 4.0: rename it to toolApproval, which takes the same settings. Remove it beside tools: [\"preset:none\"] or when it is null" -}}
{{- end -}}
{{- $items := .Values.tools -}}
{{- $settings := false -}}
{{- if not (kindIs "invalid" .Values.toolApproval) -}}
  {{- if not (has .Values.toolApproval (list "Allow" "Ask" "Block")) -}}
    {{- fail (printf "toolApproval %v is invalid: expected Allow, Ask or Block (case-sensitive)" .Values.toolApproval) -}}
  {{- end -}}
  {{- $settings = true -}}
{{- end -}}
{{- if kindIs "invalid" $items -}}
  {{- fail "tools is null: leave it out for the default, declare tools: [\"preset:none\"] for an agent without tools, or tools: [\"preset:full\"] for everything the gateway exposes" -}}
{{- end -}}
{{- if not (kindIs "slice" $items) -}}
  {{- fail (printf "tools must be a list of selectors, got %s" (kindOf $items)) -}}
{{- end -}}
{{- if eq (len $items) 0 -}}
  {{- fail "tools is empty: an agent without tools declares tools: [\"preset:none\"]" -}}
{{- end -}}
{{- if gt (len $items) 128 -}}
  {{- fail (printf "tools has %d items, above the limit of 128: define a preset (muster toolsetPresets) and select it with preset:<name>" (len $items)) -}}
{{- end -}}
{{- $selectors := list -}}
{{- range $items -}}
  {{- $sel := . -}}
  {{- if kindIs "map" . -}}
    {{- if ne (len .) 1 -}}
      {{- fail (printf "tools item %v must have exactly one key (a selector), got %d" . (len .)) -}}
    {{- end -}}
    {{- range $k, $v := . -}}
      {{- $sel = $k -}}
      {{- if not (has $v (list "Allow" "Ask" "Block")) -}}
        {{- fail (printf "tools entry %q has the setting %v: expected Allow, Ask or Block (case-sensitive)" $k $v) -}}
      {{- end -}}
    {{- end -}}
    {{- $settings = true -}}
  {{- end -}}
  {{- if not (kindIs "string" $sel) -}}
    {{- fail (printf "tools selector %v must be a string" $sel) -}}
  {{- end -}}
  {{- if hasPrefix "toolset:" $sel -}}
    {{- fail (printf "tools selector %q: toolset:<name> is reserved for shared toolsets" $sel) -}}
  {{- end -}}
  {{- if hasPrefix "label:" $sel -}}
    {{- fail (printf "tools selector %q: label: selectors are allowed inside presets only" $sel) -}}
  {{- end -}}
  {{- if not (regexMatch `^(preset|server|workflow|tool):[^\s,]+$` $sel) -}}
    {{- fail (printf "tools selector %q is invalid: expected preset:<name>, server:<name>, workflow:<name> or tool:<name> (exact name, no whitespace or commas)" $sel) -}}
  {{- end -}}
  {{- if has $sel $selectors -}}
    {{- fail (printf "tools selector %q is listed more than once: remove the repeated entry, a selector appears once, with or without a setting" $sel) -}}
  {{- end -}}
  {{- $selectors = append $selectors $sel -}}
{{- end -}}
{{- $bytes := len (join "," $selectors) -}}
{{- if gt $bytes 8192 -}}
  {{- fail (printf "tools encodes to %d bytes, above the inline limit of 8192: define a preset (muster toolsetPresets) and select it with preset:<name>" $bytes) -}}
{{- end -}}
{{- if has "preset:none" $selectors -}}
  {{- if gt (len $selectors) 1 -}}
    {{- fail "tools: preset:none cannot be combined with other entries: remove it to keep the others, a chat-only agent declares tools: [\"preset:none\"]" -}}
  {{- end -}}
  {{- if $settings -}}
    {{- fail "tools: preset:none cannot carry a setting (Allow, Ask or Block) and takes no toolApproval: a chat-only agent has no tools to approve" -}}
  {{- end -}}
{{- end -}}
{{- toJson $selectors -}}
{{- end -}}

{{/*
The agent's approval settings as the X-Muster-Tool-Approval header value:
"<selector>=<Setting>" per tools entry with a setting, then "default=<Setting>",
joined by commas (`default` is muster's name for toolApproval); empty without
settings. muster applies it to requests that
no Session binding with agent-manager's settings covers (Sessions not started
through agent-manager): it carries no grants, so it can only make tools
stricter than their connectors' settings.
*/}}
{{- define "agent.tools.approvalHeader" -}}
{{- $parts := list -}}
{{- range .Values.tools -}}
  {{- if kindIs "map" . -}}
    {{- range $k, $v := . -}}
      {{- $parts = append $parts (printf "%s=%s" $k $v) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- if not (kindIs "invalid" .Values.toolApproval) -}}
  {{- $parts = append $parts (printf "default=%s" .Values.toolApproval) -}}
{{- end -}}
{{- join "," $parts -}}
{{- end -}}

{{/*
Validate the tool list (see agent.tools.resolve); prints nothing.
*/}}
{{- define "agent.toolset.validate" -}}
{{- $_ := include "agent.tools.resolve" . -}}
{{- end -}}

{{/*
"true" when the tool list is exactly ["preset:none"]: the agent has no tools,
so neither the RemoteMCPServer nor the muster binding is rendered.
*/}}
{{- define "agent.toolset.isNone" -}}
{{- if eq (include "agent.tools.resolve" .) "[\"preset:none\"]" -}}true{{- end -}}
{{- end -}}

{{/*
The X-Muster-Toolset header value: the selectors (settings stripped) joined by
"," (no spaces).
*/}}
{{- define "agent.toolset.header" -}}
{{- join "," (include "agent.tools.resolve" . | fromJsonArray) -}}
{{- end -}}

{{/*
"true" when the agent is bound to muster: muster.enabled and the tool list is
not exactly ["preset:none"]. Gates the RemoteMCPServer and the binding alike.
*/}}
{{- define "agent.musterBinding" -}}
{{- include "agent.toolset.validate" . -}}
{{- if and .Values.muster.enabled (not (include "agent.toolset.isNone" .)) -}}true{{- end -}}
{{- end -}}

{{/*
Description of the agent's RemoteMCPServer: names the agent and its toolset.
*/}}
{{- define "remotemcpserver.description" -}}
{{- printf "muster MCP gateway of agent %s (toolset %s)" (include "agent.name" .) (include "agent.toolset.header" .) -}}
{{- end -}}

{{- /*
agent.systemPrompt is systemMessage followed by the sections of
agent.platformPrompt. A network access note inside systemMessage (a line that
is the note's heading, and the paragraph after it up to the next blank line)
is replaced by the chart's: the prompt carries the note once, in the chart's
wording, whether or not agent.platformPrompt.egressNote is set.
*/ -}}
{{- define "agent.systemPrompt" -}}
{{- $prompt := .Values.agent.systemMessage -}}
{{- $egressNote := dig "platformPrompt" "egressNote" false .Values.agent -}}
{{- $own := regexReplaceAll `(?m)\s*^[ \t]*## Network access \(set by the platform\)[ \t]*\r?$(?:\n[ \t]*\r?$)*(?:\n[^\r\n]*\S[^\r\n]*\r?$)*` $prompt "" -}}
{{- if ne $own $prompt -}}
{{- $prompt = regexReplaceAll `\A(?:[ \t]*\r?\n)+` $own "" -}}
{{- $egressNote = true -}}
{{- end -}}
{{- if $egressNote -}}
{{- $prompt = regexReplaceAll `\s+\z` $prompt "" -}}
{{- $note := include "agent.egressNote" . -}}
{{- $prompt = ternary $note (printf "%s\n\n%s" $prompt $note) (eq $prompt "") -}}
{{- end -}}
{{- regexReplaceAll `\n+\z` $prompt "" -}}
{{- end -}}

{{- /*
agent.egressNote tells a coding agent what its sandbox reaches, so a refused
request reads as policy rather than as an outage. A Session's toolchains bring
origins of their own, which differ per Session, so the note names them by
place.
*/ -}}
{{- define "agent.egressNote" -}}
## Network access (set by the platform)

Besides your model and your tools, your sandbox reaches only {{ with .Values.agent.egress }}these origins: {{ join ", " . }}, and {{ end }}the registries of the toolchains mounted under /opt/kagent/tools. A request to any other host is refused by the egress policy and shows up as a failed command or tool call (connection refused, reset or 403). It is not transient: do not retry it or work around it; say which host the task needs.
{{- end -}}

{{- /*
agent.egress.validate mirrors the Agent CRD's rule for spec.egress (HTTP(S)
origins and tls:// origins with a port) so a bad origin fails the render naming
the entry, before the API server does.
*/ -}}
{{/*
The EgressPolicy that carries agent.egress: named <agent>-egress, the name
kagent's 1.x to 2.0 conversion gives the policy it creates from an Agent's
spec.egress, so the release adopts that policy on its first 2.0 upgrade.
*/}}
{{- define "agent.egressPolicyName" -}}
{{- printf "%s-egress" (include "agent.name" .) -}}
{{- end -}}

{{/*
The Agent's spec.egressPolicyRefs names: agent.egressPolicyRefs, then the
policy of agent.egress when it has origins, the order kagent's conversion
writes. kagent admits at most 16.
*/}}
{{- define "agent.egressPolicyRefs" -}}
{{- $own := include "agent.egressPolicyName" . -}}
{{- $refs := list -}}
{{- range .Values.agent.egressPolicyRefs -}}
{{- if and $.Values.agent.egress (eq . $own) -}}
{{- fail (printf "agent.egressPolicyRefs names %q, the EgressPolicy this chart renders from agent.egress" .) -}}
{{- end -}}
{{- $refs = append $refs . -}}
{{- end -}}
{{- if .Values.agent.egress -}}
{{- $refs = append $refs $own -}}
{{- end -}}
{{- if gt (len $refs) 16 -}}
{{- fail (printf "agent.egressPolicyRefs has %d names and agent.egress takes one more: kagent admits at most 16 EgressPolicy references" (len .Values.agent.egressPolicyRefs)) -}}
{{- end -}}
{{- toYaml $refs -}}
{{- end -}}

{{- define "agent.egress.validate" -}}
{{- range $i, $origin := .Values.agent.egress -}}
{{- if ne (kindOf $origin) "string" -}}
{{- fail (printf "agent.egress[%d] must be a string, got %s" $i (kindOf $origin)) -}}
{{- end -}}
{{- if not (regexMatch `^(https?://(\*\.([a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?\.)+|([a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?\.)*)[a-z]([-a-z0-9]{0,61}[a-z0-9])?(:([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5]))?|tls://(\*\.([a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?\.)+|([a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?\.)*)[a-z]([-a-z0-9]{0,61}[a-z0-9])?:([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5]))$` $origin) -}}
{{- fail (printf "agent.egress[%d] %q is not an egress origin: expected http(s)://<host>[:port] or tls://<host>:<port> with no path, the host optionally starting with a *. wildcard label over at least two labels" $i $origin) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Validate the skills beyond what the values schema can express: a skill name is
enabled once across skills[] and every plugin's selection, which the Harness
refuses otherwise. Everything else (exactly one of git/oci, full commit id,
digest-pinned image, relative path) is the schema's job. Fails the render
naming the entry.
*/}}
{{- define "agent.skills.validate" -}}
{{- $seen := dict -}}
{{- range $i, $skill := .Values.skills -}}
  {{- if hasKey $seen $skill.name -}}
    {{- fail (printf "skills[%d].name %q is already used by %s: skill names must be unique" $i $skill.name (get $seen $skill.name)) -}}
  {{- end -}}
  {{- $_ := set $seen $skill.name (printf "skills[%d]" $i) -}}
{{- end -}}
{{- range $i, $plugin := .Values.plugins -}}
  {{- range $j, $name := $plugin.skills -}}
    {{- if hasKey $seen $name -}}
      {{- fail (printf "plugins[%d].skills[%d] %q is already used by %s: skill names must be unique" $i $j $name (get $seen $name)) -}}
    {{- end -}}
    {{- $_ := set $seen $name (printf "plugins[%d].skills[%d]" $i $j) -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/*
The Secret a git source is read with, empty for an anonymous fetch:
skillsGitAuthSecretRef.name for every source, else the entry of
skillsGitAuthSecretRefs whose host is the URL's. Context: dict "url", "field"
(the value path, for the failure message) and "values" (the chart's). Hosts
compare without case and without the port 443.
*/}}
{{- define "agent.gitCredential" -}}
{{- $name := (.values.skillsGitAuthSecretRef | default dict).name -}}
{{- $refs := .values.skillsGitAuthSecretRefs | default list -}}
{{- if and $name $refs -}}
  {{- fail "skillsGitAuthSecretRef.name and skillsGitAuthSecretRefs are both set: name one Secret for every git source, or one per host" -}}
{{- end -}}
{{- if $refs -}}
  {{- $host := (urlParse .url).host | lower | trimSuffix ":443" -}}
  {{- $seen := dict -}}
  {{- range $i, $ref := $refs -}}
    {{- $refHost := $ref.host | lower | trimSuffix ":443" -}}
    {{- if hasKey $seen $refHost -}}
      {{- fail (printf "skillsGitAuthSecretRefs[%d].host %q is already used by skillsGitAuthSecretRefs[%d]: a host has one credential" $i $ref.host (get $seen $refHost)) -}}
    {{- end -}}
    {{- $_ := set $seen $refHost $i -}}
    {{- if eq $refHost $host -}}
      {{- if not (hasPrefix "https://" $.url) -}}
        {{- fail (printf "%s: skillsGitAuthSecretRefs[%d] is for this source's host, so it needs an https:// URL; got %q" $.field $i $.url) -}}
      {{- end -}}
      {{- $name = $ref.name -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- $name -}}
{{- end -}}

{{/*
One immutable artifact source {git|oci, path} from a value entry {git|oci,
path}. Context: dict "entry", "field" (the value path, for the failure
message) and "values" (the chart's). A git source with a credential
("agent.gitCredential") carries credentialRef {name, key: token}; the CRD
admits a credential on an https URL only, so a plain http source fails the
render here, naming the entry.
*/}}
{{- define "agent.artifactSource" -}}
{{- $entry := .entry -}}
{{- with $entry.git }}
git:
  url: {{ .url | quote }}
  commit: {{ .commit | quote }}
  {{- $credential := include "agent.gitCredential" (dict "url" .url "field" $.field "values" $.values) }}
  {{- if $credential }}
  {{- if not (hasPrefix "https://" .url) }}
    {{- fail (printf "%s: skillsGitAuthSecretRef.name is set, so every git source needs an https:// URL (the credential is offered to the source's https host only); got %q" $.field .url) }}
  {{- end }}
  credentialRef:
    name: {{ $credential | quote }}
    key: token
  {{- end }}
{{- end }}
{{- with $entry.oci }}
oci: {{ . | quote }}
{{- end }}
{{- with $entry.path }}
path: {{ . | quote }}
{{- end }}
{{- end -}}

{{/*
The template's spec.skills: every value entry {name, git|oci, path} as a
{name, source: {git|oci, path}} item, a git source with the credential
"agent.gitCredential" finds for it.
*/}}
{{- define "agent.skills" -}}
{{- range $i, $skill := .Values.skills }}
- name: {{ $skill.name | quote }}
  source:
    {{- include "agent.artifactSource" (dict "entry" $skill "field" (printf "skills[%d] %q" $i $skill.name) "values" $.Values) | nindent 4 }}
{{- end }}
{{- end -}}

{{/*
The template's spec.plugins: every value entry {git|oci, path, skills} as a
{source: {git|oci, path}, skills} item, skills only when the entry selects
some. A git plugin is read with the same credential as a git skill of its host.
*/}}
{{- define "agent.plugins" -}}
{{- range $i, $plugin := .Values.plugins }}
- source:
    {{- include "agent.artifactSource" (dict "entry" $plugin "field" (printf "plugins[%d]" $i) "values" $.Values) | nindent 4 }}
  {{- with $plugin.skills }}
  skills:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- end }}
{{- end -}}

{{/*
The curated template spec (the Agent's spec.template) built from the values
contract.
*/}}
{{- define "agent.curatedSpec" -}}
{{- include "agent.skills.validate" . -}}
{{- with .Values.agent.description }}
description: {{ . | quote }}
{{- end }}
{{- with .Values.modelConfig.name }}
modelConfig:
  name: {{ . | quote }}
{{- end }}
systemPrompt: {{ include "agent.systemPrompt" . | toJson }}
{{- with .Values.skills }}
skills:
  {{- include "agent.skills" $ | nindent 2 }}
{{- end }}
{{- with .Values.plugins }}
plugins:
  {{- include "agent.plugins" $ | nindent 2 }}
{{- end }}
{{- $muster := include "agent.musterBinding" . -}}
{{- if or $muster .Values.extraTools }}
tools:
  {{- if $muster }}
  - mcp:
      server:
        kind: RemoteMCPServer
        name: {{ include "agent.name" . | quote }}
      {{- with .Values.muster.tools }}
      tools:
        {{- toYaml . | nindent 8 }}
      {{- end }}
  {{- end }}
  {{- with .Values.extraTools }}
  {{- toYaml . | nindent 2 }}
  {{- end }}
{{- end }}
{{- end -}}

{{/*
The final template spec: extraAgentSpec deep-merged over the curated spec,
with the escape hatch winning on conflicts.
*/}}
{{- define "agent.spec" -}}
{{- $curated := fromYaml (include "agent.curatedSpec" .) -}}
{{- toYaml (mustMergeOverwrite $curated (deepCopy .Values.extraAgentSpec)) -}}
{{- end -}}
