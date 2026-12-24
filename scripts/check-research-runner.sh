#!/usr/bin/env bash
# Read-only check for the shared Samara research runner.
# No Secret reads, artifact downloads, logs, or writes.
set -euo pipefail
for cmd in kubectl gh jq; do
  command -v "$cmd" >/dev/null || { printf 'Missing command: %s\n' "$cmd" >&2; exit 1; }
done

repo=jfreeland/mldegrees
since=2026-12-24T14:15:00Z
result=0
ok() { printf 'ok: %s\n' "$*"; }
bad() { printf 'problem: %s\n' "$*"; result=1; }
incomplete() { printf '%s: %s\n' "$1" "$2"; if [[ $result == 0 ]]; then result=2; fi; }
pend() { incomplete pending "$*"; }
kjson() { kubectl --context=samara --request-timeout=20s "$@" -o json; }
ghget() { gh api --hostname github.com --method GET "$1"; }
show() {
  local prefix=$1 kind detail
  while IFS=$'\t' read -r kind detail; do
    [[ -n ${kind:-} ]] || continue
    case $kind in
      ok) ok "$prefix$detail" ;;
      pending) pend "$prefix$detail" ;;
      refresh) incomplete "pending refresh" "$prefix$detail" ;;
      expired) incomplete expired "$prefix$detail" ;;
      *) bad "$prefix$detail" ;;
    esac
  done
}

# Keep only the check results. Never print controller messages or pod specs.
cluster_check() {
  local subject=$1 filter=$2 lines
  shift 2
  if lines=$(kjson "$@" 2>/dev/null | jq -er "$filter" 2>/dev/null); then
    show "" <<<"$lines"
  else
    bad "$subject unreadable"
  fi
}

# Variables in these filters belong to jq.
# shellcheck disable=SC2016
cluster_check "HelmRelease conditions" '
  .items as $items | "arc-controller", "ml-research", "onepassword" | . as $name
  | if any($items[] | select(.metadata.name == $name) | .status.conditions[]?;
           .type == "Ready" and .status == "True")
    then "ok\tHelmRelease \($name) Ready" else "bad\tHelmRelease \($name) not Ready or missing" end
' -n flux-system get helmrelease arc-controller ml-research onepassword

# shellcheck disable=SC2016
cluster_check "OnePasswordItem conditions" '
  .items as $items | "ghcr", "runner-auth" | . as $name
  | ($items | map(select(.metadata.name == $name)) | first) as $item
  | ($item.status.conditions // [] | map(select(.type == "Ready")) | last) as $ready
  | if $item == null then "bad\tOnePasswordItem \($name) missing"
    elif $ready == null then "refresh\tOnePasswordItem \($name) Ready not reported"
    elif $ready.status == "True" then "ok\tOnePasswordItem \($name) Ready"
    elif $ready.status == "Unknown" or
      ([$ready.reason, $ready.message] | join(" ") | test("rate.?limit|requeue|refresh.?pending|waiting for refresh|429"; "i"))
    then "refresh\tOnePasswordItem \($name) waiting for reconciliation"
    else "bad\tOnePasswordItem \($name) Ready is not True" end
' -n arc-mldegrees get onepassworditems.onepassword.com

# shellcheck disable=SC2016
cluster_check "ARC pods" '
  .items as $pods | "controller-manager", "runner-scale-set-listener" | . as $c
  | [$pods[] | select(.metadata.labels["app.kubernetes.io/component"] == $c)] as $m
  | if ($m | length) == 0 then "bad\t\($c) pod missing"
    elif all($m[]; any(.status.conditions[]?; .type == "Ready" and .status == "True"))
    then "ok\t\($c) pod Ready" else "bad\t\($c) pod Ready is not True" end
' -n arc-system get pods -l 'app.kubernetes.io/component in (controller-manager,runner-scale-set-listener)'

cluster_check "ARC scale set" '
  if .spec.minRunners == 0 and .spec.maxRunners == 1 and .status.phase == "Running"
  then "ok\tml-research Running, 0–1 workers" else "bad\tcheck ml-research phase and worker bounds" end
' -n arc-mldegrees get autoscalingrunnersets.actions.github.com ml-research

# shellcheck disable=SC2016
cluster_check "sandbox deployments" '
  .items as $items | "backend", "frontend", "sandboxes-control" | . as $name
  | ($items | map(select(.metadata.name == $name)) | first) as $d
  | if ($d.spec.replicas // 0) > 0 and ($d.status.availableReplicas // 0) >= $d.spec.replicas
    then "ok\tsandboxes/\($name) available" else "bad\tsandboxes/\($name) unavailable or missing" end
' -n sandboxes get deployments backend frontend sandboxes-control

# shellcheck disable=SC2016
cluster_check "runner pods" '
  def sock: test("docker\\.sock|containerd\\.sock|crio\\.sock|/var/run/docker"; "i");
  if (.items | type) != "array" then "bad\trunner pod list invalid"
  elif (.items | length) == 0 then "ok\tarc-mldegrees has no runner pod"
  elif (.items | length) > 1 then "bad\tarc-mldegrees has more than one pod"
  else
    .items[0].spec as $p | ($p.containers[0] // {}) as $c | [$p.volumes[]?] as $vols
    | [
        (select($p.automountServiceAccountToken != false or any($vols[].projected.sources[]?; .serviceAccountToken != null))
          | "allows a service account token"),
        (select(any($vols[]; .secret != null or .persistentVolumeClaim != null)
          or any($vols[].projected.sources[]?; .secret != null)) | "has a Secret or persistent volume"),
        (select($p.hostNetwork == true or $p.hostPID == true or $p.hostIPC == true
          or any($vols[]; .hostPath != null or (.name // "" | sock))
          or any($p.containers[]?.volumeMounts[]?; .mountPath // "" | sock))
          | "has host or socket access"),
        (select(any($p.containers[]?; .securityContext.privileged == true)) | "is privileged"),
        (select(($p.containers | length) != 1 or $c.name != "runner"
          or ($p.initContainers | length) > 0 or ($p.ephemeralContainers | length) > 0)
          | "is not a single runner container"),
        (select($p.securityContext.runAsNonRoot != true or $p.securityContext.runAsUser != 1001
          or $c.securityContext.runAsNonRoot == false
          or ($c.securityContext.runAsUser != null and $c.securityContext.runAsUser != 1001)
          or $p.securityContext.seccompProfile.type != "RuntimeDefault"
          or $c.securityContext.allowPrivilegeEscalation != false
          or (($c.securityContext.capabilities.drop // []) | index("ALL") == null)
          or ($c.securityContext.capabilities.add | length) > 0
          or ($c.securityContext.seccompProfile.type // "RuntimeDefault") != "RuntimeDefault")
          | "is outside the restricted runner profile"),
        (select((["1", "1000m"] | index($c.resources.limits.cpu // "")) == null
          or (["3Gi", "3072Mi"] | index($c.resources.limits.memory // "")) == null
          or (["4Gi", "4096Mi"] | index($c.resources.limits["ephemeral-storage"] // "")) == null)
          | "limits are not 1 CPU, 3Gi memory, 4Gi ephemeral")
      ] | if length == 0 then "ok\trunner pod limits and restricted security"
          else "bad\trunner pod " + join("; ") end,
          "pending\tone runner pod present; return to zero not yet observed"
  end
' -n arc-mldegrees get pods

cluster_check "ephemeral runners" '
  if (.items | type) != "array" then "bad\tephemeral runner list invalid"
  elif (.items | length) == 0 then "ok\tno ephemeral runner objects"
  elif (.items | length) == 1 then "pending\tone ephemeral runner; cleanup not yet observed"
  else "bad\tmore than one ephemeral runner" end
' -n arc-mldegrees get ephemeralrunners.actions.github.com

registered=$(ghget "repos/${repo}/actions/runners?per_page=100" 2>/dev/null | jq -er '
  if .total_count != (.runners | length) then error("incomplete")
  else [.runners[] | select(.name | startswith("ml-research-runner-"))] | length end
') || registered=unreadable
case "$registered" in
  0) ok "no registered research workers" ;;
  1) pend "one registered research worker; cleanup not yet observed" ;;
  unreadable) bad "GitHub runner list unreadable or truncated" ;;
  *) bad "more than one registered research worker" ;;
esac

if ghget "repos/${repo}/actions/variables/SAMARA_RESEARCH" 2>/dev/null | jq -e '.value == "true"' >/dev/null; then
  ok "SAMARA_RESEARCH is true"
else
  bad "SAMARA_RESEARCH is unreadable or not true"
fi

classify_jobs=$(cat <<'JQ'
def step($name):
  [.steps[]? | select(.name == $name)] as $found
  | if ($found | length) != 1 then "problem\t\($name) missing or ambiguous"
    elif $found[0].conclusion == "success" then "ok\t\($name)"
    elif $found[0].conclusion == "skipped" then "problem\t\($name) skipped"
    else "problem\t\($name) unsuccessful" end;
def worker($audit):
  (if (.runner_name // "" | startswith("ml-research-runner-")) then "ok\tSamara worker"
   else "problem\tworker missing prefix ml-research-runner-" end),
  step("restore ChatGPT session"),
  (if $audit then
     step("audit program batches"), step("preserve audit evidence"), step("report review queue health")
   else
     step("reconcile discovered programs"), step("preserve discovery evidence")
   end),
  step("report discovery queue health"),
  step("preserve refreshed ChatGPT session");
def publisher:
  (if (.runner_name // "" | startswith("GitHub Actions ")) and .labels == ["ubuntu-latest"]
   then "ok\tGitHub-hosted publication runner"
   else "problem\tpublication runner not confirmed GitHub-hosted" end),
  step("publish catalog");
def job($name; checks):
  [.jobs[] | select(.name == $name)] as $matches
  | if ($matches | length) != 1 then "problem\t\($name) missing or ambiguous"
    elif $matches[0].status != "completed" then "pending\t\($name)"
    else $matches[0] | (if .conclusion != "success" then "problem\t\($name) unsuccessful" else empty end), checks
    end;
($wf == "audit-programs.yml") as $audit
| (if $audit then "audit programs and deploy" else "discover programs and deploy" end) as $worker
| if .total_count != (.jobs | length) then "problem\tincomplete job list"
  else job($worker; worker($audit)), job("deploy / publish"; publisher) end
JQ
)

check_workflow() {
  local wf=$1 url runs total id status conclusion updated jobs arts lines evidence
  url="repos/${repo}/actions/workflows/${wf}/runs?branch=main&event=schedule&per_page=1&created=%3E%3D${since}"
  runs=$(ghget "$url" 2>/dev/null) || { bad "$wf run lookup failed"; return; }
  total=$(jq -er 'select(.workflow_runs | type == "array") | .total_count' <<<"$runs" 2>/dev/null) || total=invalid
  [[ $total =~ ^[0-9]+$ ]] || { bad "$wf run lookup failed"; return; }
  [[ $total -eq 0 ]] && { pend "$wf no scheduled run since migration"; return; }
  if [[ $total -gt 1 ]]; then
    runs=$(ghget "${url}&page=${total}" 2>/dev/null) || { bad "$wf run lookup failed"; return; }
  fi
  IFS=$'\t' read -r id status conclusion updated < <(jq -r --arg since "$since" --argjson total "$total" '
    select(.total_count == $total) | .workflow_runs[0]
    | select(.event == "schedule" and .head_branch == "main" and .created_at >= $since)
    | [.id, .status, .conclusion // "unknown", .updated_at // .created_at] | @tsv
  ' <<<"$runs" 2>/dev/null) || true
  [[ ${id:-} =~ ^[0-9]+$ ]] || { bad "$wf scheduled run lookup was not limited to the migration"; return; }
  printf '%s: https://github.com/%s/actions/runs/%s\n' "$wf" "$repo" "$id"
  case $status in
    completed) if [[ $conclusion != success ]]; then bad "$wf run $id unsuccessful"; fi ;;
    queued | in_progress | waiting | pending | requested | action_required) pend "$wf run $id $status"; return ;;
    *) bad "$wf run $id has an unexpected status"; return ;;
  esac
  jobs=$(ghget "repos/${repo}/actions/runs/${id}/jobs?per_page=20" 2>/dev/null) || { bad "$wf run $id jobs unreadable"; return; }
  lines=$(jq -er --arg wf "$wf" "$classify_jobs" <<<"$jobs" 2>/dev/null) || { bad "$wf run $id job summary failed"; return; }
  show "$wf run $id " <<<"$lines"
  if [[ $lines == *$'pending\t'* ]]; then return; fi
  arts=$(ghget "repos/${repo}/actions/runs/${id}/artifacts?per_page=100" 2>/dev/null) || { bad "$wf run $id artifact lookup failed"; return; }
  if [[ $wf == audit-programs.yml ]]; then evidence=program-audit-evidence; else evidence=program-discovery-evidence; fi
  lines=$(jq -er --arg updated "$updated" --arg evidence "$evidence" '
    def artifact($name; $days):
      ([.artifacts[] | select(.name == $name)] | max_by(.created_at)) as $hit
      | ($updated | sub("\\.[0-9]+"; "") | fromdateiso8601) as $end
      | if $hit.expired == false and ($hit.size_in_bytes | type == "number" and . > 0)
        then "ok\t\($name) nonempty (\($hit.size_in_bytes) bytes)"
        elif ($hit == null or $hit.expired == true) and $end <= (now - $days * 86400)
        then "expired\t\($name) outside \($days)-day retention"
        elif $hit == null then "problem\t\($name) missing"
        elif $hit.expired == true then "problem\t\($name) expired early"
        else "problem\t\($name) empty or invalid" end;
    if .total_count != (.artifacts | length) then "problem\tincomplete artifact list"
    else artifact("codex-auth-state"; 90), artifact($evidence; 30) end
  ' <<<"$arts" 2>/dev/null) || { bad "$wf run $id artifact summary failed"; return; }
  show "$wf run $id " <<<"$lines"
}

check_workflow audit-programs.yml
check_workflow discover-programs.yml
exit "$result"
