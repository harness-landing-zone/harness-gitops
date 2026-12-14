# Platform team namespaces

The spoke bootstrap loads `team-access` from the [spoke catalogue](../values.yaml)
at the configured fleet Git revision. The ApplicationSet requires a registered spoke with tenant and
environment labels, `enable_agents: "true"`, `enable_workload_access: "true"`,
and a matching `<spoke>/values.yaml` containing the approved namespace list.
Staging is opted in. Prod joins after Platform publishes its member example
as `spoke-prod.yaml`.

`<spoke>-team-access` uses `teams-bootstrap` to create the listed
namespaces, enforce restricted Pod Security, and bind a separate
`workload-deployer` service account in each namespace. Each account can
write approved workload kinds only in its own namespace. The namespaced
roles grant no Secret access, impersonation, RBAC writes or cluster
resources.

The repository connection, Argo CD destination, team AppProjects, Harness
mappings and workload delivery are deferred. The existing default
AppProject continues to deny sources and destinations.

Removing an opt-in or values file stops generation. The fleet's create-update
policy preserves the existing Application. To revoke access, remove the
affected RoleBindings. Team namespaces are retained. The namespace and RBAC
boundaries have been checked with offline Helm renders.
