# Keycloak Installation and Configuration


## The chart

`keycloak-chart` is an umbrella over two charts that run the official images:

| Dependency | Chart | What it runs |
|---|---|---|
| `keycloakx` | [codecentric/helm-charts](https://github.com/codecentric/helm-charts/tree/master/charts/keycloakx) | `quay.io/keycloak/keycloak` |
| `postgres` | [CloudPirates-io/helm-charts](https://github.com/CloudPirates-io/helm-charts/tree/main/charts/postgres) | `docker.io/postgres`, Keycloak's database |

Chart and image versions are pinned in `Chart.yaml` and `base.values.yaml`.

It replaced the Bitnami `keycloak` chart and its bundled Bitnami PostgreSQL (deprecated,
no security updates). Neither Keycloak nor PostgreSQL publishes an official Helm chart,
so these are the closest equivalents on the official images.

Values are nested under the dependency they configure (`keycloakx:` and `postgres:`),
plus `jobs:` and `domain:` for this chart's own templates. `base.values.yaml` holds
everything shared; `lcl.values.yaml` and `snbx.values.yaml` hold the domain and the
Keycloak environment (`keycloakx.extraEnv`, a single string in that chart, so each level
file carries all of it).

Unlike `oauth2-proxy-chart`, this umbrella has templates of its own: the three
post-install/post-upgrade hook Jobs, which are ours rather than any chart's.

| Job | Weight | What it does |
|---|---|---|
| `keycloak-release-realm-import` | 5 | keycloak-config-cli imports the `users` realm from the `keycloak-users-realm` ConfigMap |
| `keycloak-oauthproxy-sync` | 15 | reads the `oauth2-proxy` client secret from Keycloak and writes `oauthproxy-client-secret` into the `keycloak` and `oauth2-proxy` namespaces, restarts the oauth2-proxy pods |
| `keycloak-kiali-sync` | 20 | creates the master-realm `kiali-client` if absent, writes its secret to `kiali/kiali` and `grafana/grafana-oauth`, restarts both pods |

The official kubectl image has no shell, so each kubectl step in the syncs is its own
single-command container; the Keycloak image (bash and `kcadm.sh`) prepares the
manifests. `jobs.enabled: false` turns all three off.

On the cluster, FluxCD installs it from the `boucio-charts` OCI registry as release
`keycloak-release`, with these values files and the realm export delivered through the
`clusters/components/keycloak` submodule. CI publishes the chart on the default branch
(`build` + `publish-oci`).

The realm exports (`local/`, `sandbox/`, from `version-25` on) deliberately leave out the
`realm-management` client. Keycloak creates it with every realm, and since 26.7 its Admin API
refuses any update of that client (keycloak/keycloak#49624). keycloak-config-cli updates a client
whenever it differs from the file, and a realm created on 26.8 always differs, so with the entry
present the import failed with `Cannot update client 'realm-management' ... HTTP 403` on every
fresh bootstrap. Without it, config-cli leaves the client alone and never deletes it. Keep it out
of future exports.

### Names other components depend on

| Object | Name | Used by |
|---|---|---|
| Service (port 80) | `keycloak-release-http` | the Istio `RequestAuthentication` JWKS URLs, the `sso.*` gateway route, the backends' `OIDC_JWKS_URL`, admin-api's `KEYCLOAK_ADMIN_URL` |
| StatefulSet | `keycloak-release` | `kubectl rollout restart statefulset keycloak-release -n keycloak` |
| Service / PVC | `keycloak-db` / `data-keycloak-db-0` | Keycloak's database (bundled mode) |

The `-http` suffix is fixed by keycloakx. `http.relativePath` is `/`, so the issuer stays
`https://sso.<domain>/realms/users`.

Keycloak runs in **production mode** (`start`) with the local cache and one replica. It
uses the official image without `--optimized`, so every start includes Keycloak's build
step.

The `users` realm has brute-force detection on (temporary lockout), a password policy
(at least 12 characters, not the username), and login and admin events kept for 30 days.

### External database

`postgres.enabled: false` drops the bundled database. Point `keycloakx.database.hostname`
at the Terraform-managed instance (`infrastructure-resources/gcp/gcp-keycloak-db`); the
password still comes from `keycloak-db-secret`. Istio egress is `REGISTRY_ONLY`, so that
instance also needs a `ServiceEntry` (not wired yet).

## Secrets

None is created by this chart. All four come from External Secrets (the
`externalsecret-keycloak.yaml` file in
`infrastructure/external-secrets/externalsecrets/infra/<env>/`, see that README):

| Secret | Keys | Used for |
|---|---|---|
| `keycloak-db-secret` | `password` | the Keycloak DB user `keycloak` on `ps_keycloak_db`, and the bundled Postgres |
| `keycloak-admin-secret` | `username`, `password` | Keycloak's bootstrap admin user; the Jobs' login in `password` mode |
| `keycloak-admin-client` | `client-id`, `client-secret` | Keycloak's bootstrap admin service account; the Jobs' login in `client_credentials` mode |
| `keycloak-oauthproxy-cookie` | `cookie-secret` | oauth2-proxy's cookie secret, copied by the oauthproxy sync |

## How the Jobs log in

`jobs.adminGrantType` picks the master-realm login of all three Jobs. The default,
`client_credentials`, uses the admin service account, so the admin user can be deleted
without breaking the next upgrade or rollback. admin-api uses the same service account
(admin-api-chart `KEYCLOAK_ADMIN_GRANT_TYPE`).
`password` uses the admin user, whose Secret must then hold its real password.

`KC_BOOTSTRAP_ADMIN_*` creates both accounts, with the master `admin` role, only on an
empty database. Once the master realm exists, changing a Secret changes nothing in
Keycloak. On an existing database, or if the service account was deleted, create it once
with kcadm while Keycloak runs, logged in as any master-realm admin, then switch the
cluster to `client_credentials`. The client id and secret come from the pod's
`KC_BOOTSTRAP_ADMIN_CLIENT_*` variables, so they match `keycloak-admin-client`:
```shell
kubectl exec -it -n keycloak keycloak-release-0 -c keycloak -- bash -c '
  export HOME=/tmp; K=/opt/keycloak/bin/kcadm.sh
  read -rp "Master admin username: " U
  $K config credentials --server http://localhost:8080 --realm master --user "$U" || exit 1
  $K create clients -r master -s clientId="$KC_BOOTSTRAP_ADMIN_CLIENT_ID" \
    -s secret="$KC_BOOTSTRAP_ADMIN_CLIENT_SECRET" -s publicClient=false \
    -s serviceAccountsEnabled=true -s standardFlowEnabled=false \
    -s directAccessGrantsEnabled=false || exit 1
  $K add-roles -r master --uusername "service-account-${KC_BOOTSTRAP_ADMIN_CLIENT_ID}" \
    --rolename admin'
```
kcadm prompts for the password. `kc.sh bootstrap-admin service` does the same, but only
with every Keycloak node stopped.

## Manual install (outside GitOps)

In the cluster the namespace is created by Flux from `clusters/<env>/config/namespaces.yaml`
and the realm ConfigMap by its config kustomization. The commands below are the manual
equivalent.

1. Create the namespace with Istio enabled:
```shell
kubectl create namespace keycloak
kubectl label namespace keycloak istio-injection=enabled
```

2. Make sure the four Secrets above exist in the `keycloak` namespace, and create the
   realm ConfigMap from the current export:
```shell
kubectl create configmap keycloak-users-realm -n keycloak \
  --from-file=users-realm.json=local/local.users-realm-export.version-25.json
```

3. Fetch the dependencies and install. The values files contain the Flux variable
   `CLUSTER_DOMAIN`, which must be replaced first (Flux does it on the cluster):
```shell
helm dependency update
helm upgrade --install keycloak-release . -n keycloak \
  -f base.values.yaml -f lcl.values.yaml     # or snbx.values.yaml
```

## Create a user

The realm export carries no users; they live in Keycloak's database only.

1. Open the admin console at `https://sso.<domain>/admin/` and pick the `users` realm.
2. Click **Users**, then **Add user**, fill in the required fields and click **Create**.
3. Under **Credentials**, click **Set password**. On local, turn **Temporary** off to
   skip the reset at first login.
4. For an administrator, use **Role mapping**, then **Assign role**, and add the role.


## References

Refer to:
- https://www.keycloak.org/getting-started/getting-started-kube
- https://www.keycloak.org/documentation
- https://www.keycloak.org/server/configuration **IMPORTANT**
- https://www.keycloak.org/server/configuration-production **IMPORTANT**
- https://www.keycloak.org/server/hostname
- https://www.keycloak.org/server/db
- https://github.com/codecentric/helm-charts/tree/master/charts/keycloakx
- https://github.com/CloudPirates-io/helm-charts/tree/main/charts/postgres
- https://github.com/adorsys/keycloak-config-cli
- https://blog.ramjee.uk/istio-api-security-with-keycloak-in-kubernetes/
- https://stackoverflow.com/questions/57265755/how-to-get-client-secret-from-keycloak-using-curl
- https://www.baeldung.com/postman-keycloak-endpoints
- https://auth0.com/docs/authorization/flows/call-your-api-using-the-authorization-code-flow
- https://labs.consol.de/development/2020/05/07/istio-and-keycloak.html
- https://medium.com/@senthilrch/api-access-control-using-istio-ingress-gateway-44be659a087e
- https://medium.com/@senthilrch/api-authentication-using-istio-ingress-gateway-oauth2-proxy-and-keycloak-a980c996c259
- https://medium.com/@senthilrch/api-authentication-using-istio-ingress-gateway-oauth2-proxy-and-keycloak-part-2-of-2-dbb3fb9cd0d0
- https://medium.com/@rishabhsvats/understanding-authorization-code-flow-3946d746407
- https://hub.docker.com/u/keycloak

## License

[Elastic License 2.0](./LICENSE) — source-available; not OSI open source.
