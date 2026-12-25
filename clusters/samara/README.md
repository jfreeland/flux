# Samara

Samara is a single-node K3s cluster with the default service CIDR and local-path provisioner. The three Flux controllers track this directory and the application repositories. Keep the separate bands root out of this cluster.

## Bootstrap

1. Confirm the samara context points to the intended cluster. Install the pinned controllers with `flux install --context samara --version=v2.10.2 --components=source-controller,kustomize-controller,helm-controller`.
2. Apply namespaces first with `kubectl kustomize . | yq 'select(.kind == "Namespace")' | kubectl --context samara apply --server-side -f -`.
3. Provision Secret onepassword-service-account-token in namespace 1password, key token. Use a read-only service account scoped to the kubernetes vault. The Helm chart runs only the operator. Granting permission to create OnePasswordItem resources can expose vault data.
4. Give each private app repository its own read-only SSH deploy key. In each app namespace provision Secret git-readonly with identity, identity.pub and known_hosts. Verify the GitHub host key before provisioning.
5. Provision the remotely managed tunnel connector token as Secret tunnel in ctic, key token. Verify the Cloudflare origin addresses match the Service addresses in the manifests. Keep the account API token out of the connector.
6. Apply flux-system/sync.yaml with kubectl against samara. Check `flux get all -A --context samara` and verify frontend, API and automation responses externally.

## Operations

- The Helm post-renderers pin ClusterIPs used by the existing Cloudflare routes. The connector consumes remote configuration. Changing an Ingress alone does not update Cloudflare. Keep one route writer across clusters.
- The selectorless Services reserve inactive Prepare addresses so they cannot be assigned to unrelated applications. Verify domain control before replacing them with live endpoints.
- Before restarting bands, coordinate the worker schedule and tunnel replicas. Suspend the old worker before enabling a replacement. A CronJob concurrency policy only works within one cluster. Connectors sharing one tunnel can both receive requests.
- Local-path storage is tied to this node. Preserve the latest rotating model credentials securely before moving the worker. The initial vault seed may be stale. Avoid deleting the PVC.
- Revoke per-cluster deploy keys and the service account when retiring this cluster. Coordinate any tunnel token rotation with other replicas.
- Allow up to an hour for routine secret rotation. Verify the operator has reconciled the new item version before revoking the old credential. Rate limiting can delay refresh further.

## GitHub Actions

`actions.yaml` pins ARC 0.15.1 and watches one runner namespace. The controller and listener live in arc-system. The private repository gets at most one ephemeral runner, with no idle capacity. Only trusted main-branch research may opt in. Keep forks disabled and check repository write access before granting access to another collaborator. Anyone able to change workflows can target the runner by name. Keep deployments, pull requests and Docker jobs on GitHub.

The runner shares the production kernel. Restricted pods, namespace quotas and network policy reduce risk. Kubernetes policy alone cannot guarantee isolation from the local node. Never mount the Docker socket, host paths, production volumes, registry credentials or the registration token in a job. The operator supplies the kubelet's read-only registry Secret. Build `images/research-runner` on amd64 using rootless Podman, push to the private package and update its digest here. Refresh the runner within GitHub's supported update window. Review ARC CRD changes before upgrading the charts.

Create a fine-grained token limited to the target repository with Administration read/write. Store it as `github_token` in the operator's vault, sync as Secret `runner-auth` in arc-mldegrees, and verify the key names without printing the values. Resume the scale set in Git only after that Secret exists. Run the manual smoke workflow before enabling research. Check `kubectl --context samara -n arc-mldegrees get autoscalingrunnersets,pods` for a return to zero. Rotate the token before expiry and recheck the listener.

To roll back, clear `SAMARA_RESEARCH` in the application repository first. Let any active job finish and save its encrypted checkpoint. If a job is still queued, cancel and dispatch a fresh run on main. Set both runner counts to zero in Git to drain. Suspending a HelmRelease alone leaves its installed resources running. Remove the scale set while the controller and registration credential still exist, then remove its Secret reference, controller and namespaces in that order.

### Verify the research rollout

From the repository root, use Bash, `jq`, `kubectl` with the `samara` context and `gh` with read access to the repository's Actions runs, variables and runners:

```sh
scripts/check-research-runner.sh
```

The script checks ARC, the two OnePasswordItem `Ready` conditions, sandbox availability and `SAMARA_RESEARCH`. If a worker pod exists, it checks resource limits and security settings. Cleanup is pending while a pod, ephemeral runner or GitHub registration remains. A missing `Ready` condition leaves the item refresh unverified.

For each workflow it checks the **first scheduled run on main** since `2026-12-24T14:15:00Z`. It prints the run link and reports session restore, research, health checks, final session save and GitHub-hosted publication separately. It checks artifact metadata for nonempty evidence (30 days) and the encrypted checkpoint (90 days). It cannot verify artifact contents. It makes read-only requests and never reads Secrets, retrieves logs or downloads artifacts.

Exit codes: `0` all checks passed; `1` a problem or unreadable resource; `2` pending checks or expired evidence with no other problem. A delayed or unfinished run is pending. Let it finish on schedule.

### Sandbox Prices verification

`sandbox-verify.yaml` defines the separate ARC 0.15.1 controller and listener in `arc-sandbox-verify-system`. Its controller watches `arc-sandbox-verify` and uses the shared CRDs installed by the research controller. The `jfreeland/sandboxes` scale set is named `sandbox-verify`. It starts at zero idle runners and permits one ephemeral job pod, capped at 1 CPU, 2 GiB memory and 4 GiB ephemeral storage.

Only trusted `main` verification should target `runs-on: sandbox-verify`. Keep PRs, Docker and database services, publishing and deployment hosted. GitHub runner selection is repo-scoped, not branch-scoped, so review who can change workflows before enabling the runner. The job uses read-only checkout with `persist-credentials: false` and no release credentials or environments. The kubelet uses `sandbox-verify-ghcr` to pull the pinned image. The runner has no Kubernetes API identity, host mounts or Docker access; ARC supplies only its per-runner just-in-time bootstrap configuration. These pods share the production kernel and use the same DNS and public web egress policy as the research jobs.

**Initial sync and start:**

1. Sync the base manifests. Confirm `arc-sandbox-verify-controller` and `onepassword` are Ready in `flux-system` and the `sandbox-verify` HelmRelease is suspended. Confirm `arc-controller` and `ml-research` remain Ready.
2. In the `kubernetes` vault, provision `samara-sandbox-verify` with a `github_token` field: a fine-grained PAT limited to `jfreeland/sandboxes` with repository Administration read/write. Verify the existing `sandboxes-ghcr` read:packages item still covers the pinned runner image. Enable `sandbox-verify-credentials.yaml` in `kustomization.yaml` and sync. In `arc-sandbox-verify`, confirm the OnePasswordItems synced and the Secrets have the expected types and keys without printing values: `Opaque` with `github_token`, and `kubernetes.io/dockerconfigjson` with `.dockerconfigjson`. If the operator is rate-limited, leave the HelmRelease suspended until both items sync.
3. Remove `spec.suspend` from the `sandbox-verify` HelmRelease in Git and sync again. Check the listener in `arc-sandbox-verify-system` and the `sandbox-verify` AutoscalingRunnerSet in `arc-sandbox-verify`. Leave the workflow opt-in off until the listener is ready.
4. In a window without releases, set `SAMARA_SANDBOX_VERIFY=true` in `jfreeland/sandboxes` and dispatch the `release` workflow on `main` with `verify_only=true`. Confirm it used `sandbox-verify` and ran generated-data, invariant and parity checks at the checked-out SHA. The job sets up Node 22, uv and a Python 3.12 environment using writable `RUNNER_TOOL_CACHE`, `RUNNER_TEMP` and `/tmp`. Confirm those paths are writable and no service-account token is mounted. After completion, `kubectl --context samara -n arc-sandbox-verify get autoscalingrunnersets,ephemeralrunners,pods` should show the scale set and no ephemeral runner or job pod. Check the research listener and production headroom before leaving the opt-in enabled.

**Rollback:** Clear `SAMARA_SANDBOX_VERIFY` to route verification back to GitHub-hosted runners, let in-flight jobs finish, and cancel and redispatch any queued self-hosted jobs there. Set `minRunners: 0` and `maxRunners: 0` in Git and verify the runner namespace drains; suspension alone leaves the listener and scale set installed. For removal, remove the scale set HelmRelease first and wait for ARC to unregister it while its controller and registration Secret still exist. Then remove the credential manifests and the Sandbox controller release, followed by its namespaces and the Sandbox entry in the 1Password watch list. Revoke the dedicated token after deregistration.

## Overdue maintenance

A single CronJob owns the model authentication volume. Flux pins the automation image in sandboxes.yaml. Update that override after verifying any new private worker release. The worker needs the recovery entry point.

Catch-up checks run every ten minutes in America/New_York except for the reserved daily window. Each catch-up skips an empty overdue queue and handles at most three maintenance claims in twenty minutes. This can queue follow-up work. It does not run extra paid searches or publish proposals. A completed claim can mean waiting for evidence or engineering, not resolution.

Check the active run and recovery metrics with:

```sh
kubectl --context samara -n sandboxes get cronjobs,jobs
kubectl --context samara -n sandboxes logs job/JOB_NAME -c workers
```

Use a Git change setting suspend to true to pause future runs. Let the active job finish before moving the persistent volume. Preserve the queue's normal eligibility, cooldown and review checks.

At 10:00 Eastern the daily batch runs maintenance, discovery, audit, review and patch in order, capped at three jobs per stage. The ten-minute schedule also fires at 10:10 and 10:20 inside the recovery worker's daily window. The minute guard skips those two runs to avoid repeating paid research. The normal review and publication gates remain in force.

## ML Degrees daily pipeline

`mldegrees.yaml` runs ML Degrees' daily page monitor, catalog audit and program discovery sequentially inside a single restricted CronJob (`mldegrees/mldegrees-daily`, `17 7 * * *` UTC, `concurrencyPolicy: Forbid`) using the private `ghcr.io/jfreeland/mldegrees-worker` image. A single-owner `local-path` PVC (`mldegrees-state`) stores the rotating native Codex OAuth session (`/state/codex/auth.json`) and 30 days of rolling evidence (`/state/evidence/`). After audit or discovery runs, the worker triggers one GitHub-hosted `deploy.yml` run via `workflow_dispatch`, keeping Cloudflare credentials off Samara.

**Initial sync and cutover:**

1. Sync `mldegrees.yaml` and `operator.yaml` (`mldegrees` added to `watchNamespace`). Confirm the `mldegrees` namespace, `public-web` NetworkPolicy, `mldegrees-state` PVC and suspended `mldegrees-daily` CronJob exist.
2. In the `kubernetes` vault, provision two items:
   - `mldegrees-worker` with `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, and `GITHUB_DEPLOY_TOKEN` (a fine-grained PAT limited to `jfreeland/mldegrees` with repository Actions read/write).
   - `mldegrees-codex-auth` with `auth.json` (dedicated native Codex ChatGPT login, seeded once into the PVC).
3. Uncomment `mldegrees-credentials.yaml` in `kustomization.yaml` and sync. Verify `ghcr`, `mldegrees-worker` and `mldegrees-codex-auth` Secrets exist in `mldegrees` with the expected keys without printing values.
4. Before un-suspending `mldegrees-daily`, remove `on: schedule` from `monitor-program-pages.yml`, `audit-programs.yml` and `discover-programs.yml` in `jfreeland/mldegrees` (and wait for any in-flight GitHub job to finish) so only one owner rotates the Codex OAuth refresh token.
5. Set `suspend: false` on `mldegrees-daily` in Git, sync, and verify one run with `kubectl --context samara -n mldegrees get cronjobs,jobs` and `kubectl --context samara -n mldegrees logs job/JOB_NAME -c worker`.

**Rollback:** Set `suspend: true` on `mldegrees-daily` in Git, let any active Job finish, and restore GitHub schedules if returning to GitHub Actions. Preserve `mldegrees-state` when moving the rotating Codex auth state.
