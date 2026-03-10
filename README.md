# envoy-lab

Envoy sidecar configuration for propagating the `x-journey-id` header across Kubernetes microservices managed by ArgoCD.

## What it does

- Detects the `x-journey-id` header on incoming requests
- Forwards it to the upstream application (default Envoy behavior for custom headers)
- Injects the same header into the response back to the client (via Lua filter)
- Works for both external gateway traffic and internal service-to-service calls

## Project structure

```
.
├── envoy/
│   └── envoy.yaml              # Envoy proxy configuration (Lua filter + listeners)
├── k8s/
│   ├── deployment.yaml          # Deployment + ConfigMap + Service
│   └── argocd-application.yaml  # ArgoCD Application CR
├── scripts/
│   └── validate-header.sh       # Automated validation script
└── docker-compose.yaml          # Local testing environment
```

## Architecture

```
Client                        K8s Service            Pod
  │                             (port 8080)     ┌─────────────────────┐
  │── GET / ───────────────────►│──────────────►│  Envoy (:8080)      │
  │   x-journey-id: test-123    │               │    │ Lua: save hdr  │
  │                             │               │    ▼                 │
  │                             │               │  App (:3000)         │
  │                             │               │    │                 │
  │◄────────────────────────────│◄──────────────│  Lua: inject hdr    │
  │   200 OK                    │               │  into response      │
  │   x-journey-id: test-123    │               └─────────────────────┘
```

Every pod runs the same Envoy sidecar. For service-to-service calls, the calling app sends requests through the Envoy egress listener (`:9001`), and the receiving pod's sidecar handles the header the same way.

## Prerequisites

- Docker and Docker Compose (for local testing)
- `curl` (for manual and scripted validation)
- A Kubernetes cluster with ArgoCD (for deployment)

## Quick start — local testing

### 1. Start the stack

```bash
docker compose up -d
```

This starts two containers using host networking:
- **app** — a simple HTTP echo server on port `3000`
- **envoy** — the Envoy proxy on port `8080` (ingress) and `9901` (admin)

### 2. Send a request with the header

```bash
curl -v -H "x-journey-id: test-123" http://localhost:8080/
```

Expected output (look for the header in the response):

```
< HTTP/1.1 200 OK
< x-journey-id: test-123
```

### 3. Send a request without the header

```bash
curl -v http://localhost:8080/
```

The response should **not** contain `x-journey-id`.

### 4. Run the automated validation suite

```bash
./scripts/validate-header.sh http://localhost:8080
```

The script runs 4 tests:
1. Header is present in the response and matches the sent value
2. Requests without the header still succeed (no crash)
3. Multiple concurrent journey IDs stay isolated
4. Full verbose output for manual inspection

### 5. Tear down

```bash
docker compose down
```

## Deploying to Kubernetes (step by step)

### 1. Create a local Kubernetes cluster

You need a running K8s cluster. Pick one of the options below (all require Docker running):

#### Option A: kind (recommended — lightweight, runs K8s inside Docker)

```bash
brew install kind
kind create cluster --name envoy-lab
```

#### Option B: minikube (full-featured, supports add-ons)

```bash
brew install minikube
minikube start --profile envoy-lab
```

#### Option C: k3d (k3s in Docker — very fast startup)

```bash
brew install k3d
k3d cluster create envoy-lab
```

Verify the cluster is ready:

```bash
kubectl cluster-info
kubectl get nodes
```

You should see one node in `Ready` status.

### 2. Create the ConfigMap from the Envoy config

```bash
kubectl create configmap envoy-config --from-file=envoy.yaml=envoy/envoy.yaml
```

Verify it was created:

```bash
kubectl get configmap envoy-config -o yaml
```

### 3. Apply the Deployment and Service

```bash
kubectl apply -f k8s/deployment.yaml
```

Wait for the pods to be ready:

```bash
kubectl rollout status deployment/my-service
```

Check that both containers (app + envoy) are running in each pod:

```bash
kubectl get pods -l app=my-service
```

You should see `2/2` in the `READY` column.

### 4. Port-forward and validate

```bash
# Forward local port 8080 to the Envoy ingress inside the cluster
kubectl port-forward svc/my-service 8080:8080 &
```

Test manually:

```bash
# With header — should return x-journey-id in the response
curl -v -H "x-journey-id: test-k8s-123" http://localhost:8080/

# Without header — should succeed with no x-journey-id in the response
curl -v http://localhost:8080/
```

Run the full validation suite:

```bash
./scripts/validate-header.sh http://localhost:8080
```

All 6 checks should pass.

### 5. Check Envoy access logs

The access log includes `journey_id` as a JSON field:

```bash
kubectl logs deployment/my-service -c envoy | jq '.journey_id'
```

### 6. (Optional) Deploy via ArgoCD

```bash
# Install ArgoCD
kubectl create namespace argocd
kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml

# Wait for ArgoCD to be ready
kubectl rollout status deployment/argocd-server -n argocd
```

Edit `k8s/argocd-application.yaml` to set your repository URL, then:

```bash
kubectl apply -f k8s/argocd-application.yaml
```

ArgoCD will sync automatically with `prune` and `selfHeal` enabled.

### 7. Validate from inside the cluster (optional)

```bash
kubectl run curl-test --rm -it --image=curlimages/curl -- \
  curl -v -H "x-journey-id: test-456" http://my-service.default.svc.cluster.local:8080/
```

### 8. Tear down the cluster

```bash
# kind
kind delete cluster --name envoy-lab

# minikube
minikube delete --profile envoy-lab

# k3d
k3d cluster delete envoy-lab
```

## How the Lua filter works

Envoy forwards custom request headers upstream by default, but it does **not** copy them into the response. The Lua filter handles this:

1. **Request phase** — reads `x-journey-id` and stores it in per-stream dynamic metadata
2. **Response phase** — reads the metadata and adds the header to the response

Dynamic metadata is used because Envoy runs request and response phases in separate Lua coroutines — local variables cannot be shared between them.

## Service-to-service header propagation

The Envoy sidecar handles header propagation at the proxy level, but **the application must forward `x-journey-id` on its own outbound HTTP calls**. This is the same pattern used by Istio and Linkerd.

Example in your application code:

```python
# Python example
journey_id = request.headers.get("x-journey-id")
response = requests.get(
    "http://localhost:9001/other-service",
    headers={"x-journey-id": journey_id}
)
```

```javascript
// Node.js example
const journeyId = req.headers["x-journey-id"];
await fetch("http://localhost:9001/other-service", {
  headers: { "x-journey-id": journeyId },
});
```

The outbound request goes through the Envoy egress listener (`:9001`), which routes it to the target service's Envoy sidecar.

## Troubleshooting

### Header not in the response

- Verify the Lua filter is listed **before** the router filter in `envoy.yaml`
- Validate the config: `docker run --rm -v $(pwd)/envoy:/etc/envoy envoyproxy/envoy:v1.31-latest envoy --mode validate -c /etc/envoy/envoy.yaml`

### Header not reaching the upstream app

- Check that the K8s Service `targetPort` is `8080` (Envoy), not `3000` (app directly)
- Check Envoy access logs for the `journey_id` field

### Header lost in service-to-service calls

- The application must explicitly forward `x-journey-id` on outbound requests
- Envoy cannot inject headers it never received

### 503 errors from Envoy

- The upstream cluster DNS is not resolving
- Verify the address matches `<service>.<namespace>.svc.cluster.local`

### Duplicate x-journey-id in the response

- Both the app and the Lua filter are adding it
- Either remove the app-side logic or change `:add()` to `:replace()` in the Lua script

### Useful debug commands

```bash
# Validate config syntax
docker run --rm -v $(pwd)/envoy:/etc/envoy envoyproxy/envoy:v1.31-latest \
  envoy --mode validate -c /etc/envoy/envoy.yaml

# Check Lua filter stats
curl -s http://localhost:9901/stats | grep lua

# Dump active listener config
curl -s http://localhost:9901/config_dump | jq '.configs[] | select(.["@type"] | contains("listener"))'

# Watch access logs in real time (Kubernetes)
kubectl logs -f deployment/my-service -c envoy
```
