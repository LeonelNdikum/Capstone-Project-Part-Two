# Leo's Transport application

A Flask API and Nginx frontend for submitting and retrieving transport enquiries. Enquiries are stored in MySQL. The project runs locally with Docker Compose and deploys to Amazon EKS with a private Amazon RDS for MySQL database provisioned by Terraform.

## Prerequisites

For local development, install Git and Docker Engine or Docker Desktop with Docker Compose v2. For AWS deployment, also install AWS CLI v2, Terraform 1.10 or newer, kubectl, and envsubst (usually supplied by gettext). Configure AWS credentials with permission to manage the required VPC, EKS, ECR, RDS, IAM and load balancer resources.

## Run locally

From the repository root, build and start the API, frontend and MySQL database:

```sh
docker compose build
docker compose up -d
docker compose ps
```

Visit <http://localhost:8080>. MySQL data is stored in the named `mysql-data` volume, so it survives container restarts. The local read endpoint token is `local-dev-token`.

Submit an enquiry:

```sh
curl -X POST http://localhost:8080/api/enquiries \
  -H 'Content-Type: application/json' \
  -d '{"name":"Alex Example","email":"alex@example.com","kind":"Airport transfer","details":"Please contact me about a booking."}'
```

List enquiries:

```sh
curl http://localhost:8080/api/enquiries \
  -H 'Authorization: Bearer local-dev-token'
```

View logs with `docker compose logs -f`. Stop containers with `docker compose down`; keep the database volume. To delete the local database and all its enquiries too, run `docker compose down --volumes`.

## Deploy to AWS EKS

Terraform creates a VPC, EKS cluster, ECR repository, private RDS MySQL instance, and AWS Load Balancer Controller. Kubernetes runs the API and frontend. The database is private and accepts MySQL connections from within the VPC.

### 1. Configure AWS and deployment variables

Configure AWS CLI credentials and confirm the identity:

```sh
aws configure
aws sts get-caller-identity
```

Set the region, cluster administrator identity, namespace and the trusted public IP range that will access the Kubernetes API. Replace the example ARN and CIDR with your own values.

```sh
export AWS_REGION=eu-west-2
export DEPLOYMENT_ROLE_ARN=arn:aws:iam::123456789012:role/your-deployment-role
export ENVIRONMENT=prod
export K8S_NAMESPACE="leo-transport-$ENVIRONMENT"
export TF_VAR_aws_region="$AWS_REGION"
export TF_VAR_deployment_role_arn="$DEPLOYMENT_ROLE_ARN"
export TF_VAR_cluster_endpoint_public_access_cidrs='["203.0.113.10/32"]'
```

The cluster name is `eks-capstone-project`. Check AWS EKS support for the Kubernetes version selected in `infra/variables.tf` before deploying.

### 2. Initialize Terraform and provision infrastructure

`infra/backend.hcl` configures the remote Terraform state bucket. Create the bucket and initialize Terraform:

```sh
./infra/setup-backend.sh
```

If the ECR repository already exists in your AWS account but is not in Terraform state, import it from the `infra/` directory:

```sh
terraform -chdir=infra import aws_ecr_repository.application ecr-capstone-project-2
```

Skip the import if Terraform already manages the repository. Inspect the plan before applying, especially when adopting an existing environment:

```sh
terraform -chdir=infra plan
terraform -chdir=infra apply
```

Terraform generates the database password and stores it in Terraform state. Keep the S3 state bucket private and protected because it contains secrets. EKS and RDS incur AWS charges.

For an existing deployment migrating from DynamoDB, export and back up the enquiry data before applying. Terraform will plan to destroy the old DynamoDB table because this configuration replaces it with RDS; transfer the records to MySQL separately if you need to preserve them, and review the plan before approving it.

### 3. Configure GitHub Actions deployment

The workflow in `.github/workflows/deploy.yml` runs automatically on pushes to `prod` and pull requests targeting `prod`. It builds the API and frontend images and scans them with Trivy. A HIGH or CRITICAL vulnerability with a fix available fails the scan. Only a successful push to `prod` publishes the images to ECR and deploys them to EKS. Each image is tagged with the commit SHA, which works with the repository's immutable ECR tags.

In the GitHub repository, add these Actions secrets:

- `AWS_ACCOUNT_ID` — the 12 digit AWS account ID.
- `AWS_DEPLOY_ROLE_ARN` — IAM role ARN assumed by GitHub Actions using OIDC.
- `DB_HOST` — the RDS endpoint hostname (Terraform output `database_host`).
- `DB_PASSWORD` — the database password (Terraform output `database_password`).
- `ENQUIRIES_READ_TOKEN` — a strong token for the API read endpoint.

Configure the IAM role trust policy to accept `sts:AssumeRoleWithWebIdentity` from GitHub's OIDC provider, restricted to this repository and the `prod` branch. Grant it ECR authorization/token and image upload permissions, plus EKS cluster access and the Kubernetes permissions needed to update resources in `leo-transport-prod`. The role must be authorized in the cluster's EKS access entries (the Terraform `deployment_role_arn` access entry can be set to this role). GitHub Actions needs no AWS access for pull requests.

Provision Terraform infrastructure and create the `leo-transport-prod` namespace before the first workflow deployment. The workflow updates the Kubernetes secrets on each deployment. Protect `prod` with required status checks for both image scan jobs.

### 4. Build and push application images manually

Log in to ECR:

```sh
export ECR_REPOSITORY_URL="$(terraform -chdir=infra output -raw repository_url)"
export ECR_REGISTRY="${ECR_REPOSITORY_URL%%/*}"
aws ecr get-login-password --region "$AWS_REGION" \
  | docker login --username AWS --password-stdin "$ECR_REGISTRY"
```

Use a new tag for each release because the repository uses immutable tags:

```sh
export IMAGE_TAG=v3
docker build -t "$ECR_REPOSITORY_URL:backend-$IMAGE_TAG" ./Backend
docker push "$ECR_REPOSITORY_URL:backend-$IMAGE_TAG"
docker build -t "$ECR_REPOSITORY_URL:frontend-$IMAGE_TAG" ./Frontend
docker push "$ECR_REPOSITORY_URL:frontend-$IMAGE_TAG"
```

Update the backend and frontend image tags in `kubernetes/manifests/deployment.yml` to the tags you pushed. The checked-in manifest currently uses `v2` tags.

### 5. Connect kubectl and deploy Kubernetes resources

Configure kubectl for the cluster:

```sh
aws eks update-kubeconfig --region "$AWS_REGION" \
  --name "$(terraform -chdir=infra output -raw cluster_name)"
```

Create the namespace and API read token secret. Choose a long private token and keep it out of source control:

```sh
envsubst < kubernetes/manifests/namespace.yml | kubectl apply -f -
read -s ENQUIRIES_READ_TOKEN
kubectl create secret generic enquiries-read-token --namespace "$K8S_NAMESPACE" \
  --from-literal=token="$ENQUIRIES_READ_TOKEN" --dry-run=client -o yaml | kubectl apply -f -
```

Create the MySQL password secret from the sensitive Terraform output, then apply the application resources:

```sh
terraform -chdir=infra output -raw database_password | kubectl create secret generic mysql-credentials \
  --namespace "$K8S_NAMESPACE" --from-file=password=/dev/stdin --dry-run=client -o yaml | kubectl apply -f -
export DB_HOST="$(terraform -chdir=infra output -raw database_host)"
envsubst < kubernetes/manifests/service-account.yml | kubectl apply -f -
envsubst < kubernetes/manifests/deployment.yml | kubectl apply -f -
envsubst < kubernetes/manifests/service.yml | kubectl apply -f -
```

Wait for the rollout and load balancer address:

```sh
kubectl rollout status deployment/leo-transport-app --namespace "$K8S_NAMESPACE"
kubectl get pods,services --namespace "$K8S_NAMESPACE"
kubectl get service leo-transport-web --namespace "$K8S_NAMESPACE" --watch
```

Open the service's external address in a browser. The API creates its enquiries table on startup. Replace `YOUR_HOST` with the load balancer hostname to submit and retrieve records:

```sh
curl -X POST https://YOUR_HOST/api/enquiries \
  -H 'Content-Type: application/json' \
  -d '{"name":"Alex Example","email":"alex@example.com","kind":"Airport transfer","details":"Please contact me about a booking."}'
curl https://YOUR_HOST/api/enquiries \
  -H "Authorization: Bearer $ENQUIRIES_READ_TOKEN"
```

The API validates required fields and limits messages to 2,000 characters. The read endpoint requires the configured bearer token.

### 6. Update the application

Build and push both images with a new immutable tag, update their references in `kubernetes/manifests/deployment.yml`, then apply and wait for the rollout:

```sh
envsubst < kubernetes/manifests/deployment.yml | kubectl apply -f -
kubectl rollout status deployment/leo-transport-app --namespace "$K8S_NAMESPACE"
```

### 7. Clean up

Delete the application namespace:

```sh
kubectl delete namespace "$K8S_NAMESPACE"
```

To delete AWS infrastructure, use the same Terraform backend and AWS variables, inspect the destroy plan, then run `terraform -chdir=infra destroy`. This deletes the RDS database and its enquiries. The Terraform state bucket remains in place.

## Project structure

- `Backend/` — Flask API, MySQL persistence and container image
- `Frontend/` — static frontend and Nginx configuration
- `docker-compose.yml` — local API, frontend and MySQL stack
- `kubernetes/manifests/` — namespace, service account, Deployment and public Service
- `infra/` — Terraform for AWS networking, EKS, ECR, RDS and load balancer controller
