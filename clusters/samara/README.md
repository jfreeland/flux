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
