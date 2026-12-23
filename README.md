# Leo Transport

Leo Transport is a small transport enquiry application. The frontend is static HTML served by Nginx. Nginx forwards `/api` requests to a Flask API. The API stores enquiries in a private MySQL database on AWS.

## Architecture

```mermaid
flowchart LR
    Browser[User browser] -->|HTTP port 80| NLB[Public AWS Network Load Balancer]
    NLB --> Nginx
    subgraph Pod[One Fargate pod, two containers]
        Nginx[Nginx frontend, port 8080] -->|/api requests, port 5000| Flask[Flask API]
    end
    Flask -->|MySQL port 3306| RDS[(Private Amazon RDS MySQL)]
    GH[GitHub Actions] -->|Build, scan and push images| ECR[Amazon ECR]
    GH -->|OIDC role and kubectl| EKS[Amazon EKS]
    ECR --> Nginx
    ECR --> Flask
    TF[Terraform] --> VPC[VPC and subnets]
    TF --> EKS
    TF --> RDS
    TF --> ECR
    TF --> S3[(S3 Terraform state bucket)]
```

Terraform creates the VPC, EKS cluster, Fargate profiles, RDS database, ECR repository, and AWS Load Balancer Controller. Kubernetes runs the frontend and API as two containers in each pod. The public load balancer forwards port 80 to the frontend container on port 8080. The frontend proxies API calls to the API container in the same pod. The API connects to RDS over the private VPC network.

GitHub Actions builds and scans both container images on pull requests to `prod`. A push to `prod` builds, scans, pushes commit-tagged images to ECR, and deploys them to EKS. You can also start that workflow manually from GitHub Actions.

### Repository structure

```text
Capstone-Project-Part-Two/
├── .github/
│   └── workflows/
│       └── deploy.yml
├── Backend/
│   ├── app.py
│   ├── Dockerfile
│   └── requirements.txt
├── Frontend/
│   ├── Dockerfile
│   ├── index.html
│   ├── nginx-compose.conf
│   └── nginx.conf
├── infra/
│   ├── .gitignore
│   ├── .terraform.lock.hcl
│   ├── aws-load-balancer-controller-iam-policy.json
│   ├── backend.hcl
│   ├── main.tf
│   ├── outputs.tf
│   ├── setup-backend.sh
│   └── variables.tf
├── kubernetes/
│   └── manifests/
│       ├── deployment.yml
│       ├── namespace.yml
│       ├── service-account.yml
│       └── service.yml
├── .gitignore
├── Dockerfile
├── docker-compose.yml
├── index.html
└── README.md
```

## Requirements

- Docker with Docker Compose
- AWS CLI configured with an AWS identity allowed to manage this infrastructure
- Terraform 1.10 or newer
- `kubectl` and `envsubst` (from `gettext`)
- Optional: GitHub CLI (`gh`) to set repository secrets from the terminal
- A GitHub repository using the `prod` branch

Run repository commands from the repository root. On Leonel's machine:

```sh
cd /home/leonel/Capstone-Project-Part-Two
```

The examples below use Bash-compatible shell syntax. Set up AWS credentials before continuing:

```sh
aws configure
aws sts get-caller-identity
```

## Local development

From the repository root, build and start the local stack. This starts the frontend, API, and MySQL containers; MySQL data is kept in a Docker volume.

```sh
cd /home/leonel/Capstone-Project-Part-Two
docker compose build
docker compose up -d
docker compose ps
```

Open <http://localhost:8080>. To view logs or stop the stack:

```sh
cd /home/leonel/Capstone-Project-Part-Two
docker compose logs -f
docker compose down
```

`docker compose down -v` also deletes the local MySQL data volume.

## Deploy or rebuild AWS infrastructure

This project uses AWS region `eu-west-2`, cluster `eks-capstone-project`, namespace `leo-transport-prod`, and ECR repository `ecr-capstone-project-2`. The S3 backend bucket is `s3-capstone-eks12345-eu-west-2`. The setup script initializes Terraform using the checked-in `infra/backend.hcl` configuration.

### 1. Set the deployment values

From the repository root, set the region and namespace for the commands in this guide:

```sh
cd /home/leonel/Capstone-Project-Part-Two
export AWS_REGION=eu-west-2
export ENVIRONMENT=prod
export K8S_NAMESPACE="leo-transport-$ENVIRONMENT"
export TF_VAR_aws_region="$AWS_REGION"
```

`K8S_NAMESPACE` is used to render the Kubernetes manifests. `TF_VAR_aws_region` tells Terraform which AWS region to use.

### 2. Initialize Terraform and create the infrastructure

From the repository root, create and secure the S3 state bucket if needed, then initialize Terraform:

```sh
cd /home/leonel/Capstone-Project-Part-Two
./infra/setup-backend.sh
```

The backend bucket remains after `terraform destroy`, so Terraform can track later rebuilds. Then review and apply the infrastructure:

```sh
cd /home/leonel/Capstone-Project-Part-Two
terraform -chdir=infra plan
terraform -chdir=infra apply
```

Terraform provisions the VPC, EKS/Fargate, RDS, ECR, and load balancer controller. It grants the Terraform caller cluster administrator access and gives the GitHub Actions deployment role administrative access only within `leo-transport-prod`. Review the plan before applying because the AWS resources incur charges.

After Terraform creates the cluster, configure kubectl and create the application namespace as the Terraform caller. The GitHub role is limited to this namespace and cannot create cluster-wide resources:

```sh
cd /home/leonel/Capstone-Project-Part-Two
aws eks update-kubeconfig --region "$AWS_REGION" --name eks-capstone-project
envsubst < kubernetes/manifests/namespace.yml | kubectl apply -f -
```

If you are adopting an ECR repository that already exists but is not in Terraform state, import it before `plan`:

```sh
cd /home/leonel/Capstone-Project-Part-Two
terraform -chdir=infra import aws_ecr_repository.application ecr-capstone-project-2
```

Skip the import if Terraform already tracks the repository. The repository is configured for immutable tags, so every image build must use a new tag. Terraform is configured to remove the repository and its images during a full destroy.

### 3. Configure GitHub Actions secrets

The workflow assumes the existing AWS IAM role `arn:aws:iam::258063471393:role/github-action`. It needs GitHub OIDC trust for this repository and IAM permissions to push to ECR and call `eks:DescribeCluster`. Terraform adds the role to EKS with access scoped to `leo-transport-prod`.

Open the GitHub repository, then go to **Settings → Secrets and variables → Actions → New repository secret**. Add these three secrets: `DB_PASSWORD`, `DB_HOST`, and `ENQUIRIES_READ_TOKEN`.

From the repository root, print the Terraform database values and generate a token to paste into those GitHub secret forms:

```sh
cd /home/leonel/Capstone-Project-Part-Two
terraform -chdir=infra output -raw database_password
terraform -chdir=infra output -raw database_host
openssl rand -hex 32
```

Copy each result into the matching GitHub secret. Treat the password and token as credentials. Keep the token unchanged between deployments. After destroying and recreating infrastructure, update `DB_PASSWORD` and `DB_HOST` because the new database has a new password and endpoint. `ENQUIRIES_READ_TOKEN` can stay the same.

If you have GitHub CLI installed and authenticated in this repository, you can set the secrets without copying them into the browser:

```sh
cd /home/leonel/Capstone-Project-Part-Two
terraform -chdir=infra output -raw database_password | gh secret set DB_PASSWORD
terraform -chdir=infra output -raw database_host | gh secret set DB_HOST
openssl rand -hex 32 | gh secret set ENQUIRIES_READ_TOKEN
```

These values are used by the workflow to create or update Kubernetes secrets and render the API deployment. The workflow checks that all three secrets are present before deploying, so an unset value fails early instead of creating a broken pod.

### 4. Build and deploy with GitHub Actions

Push a commit to the `prod` branch to run the workflow:

```sh
cd /home/leonel/Capstone-Project-Part-Two
git push origin prod
```

Or open **GitHub → Actions → Build, scan and deploy → Run workflow** and choose the `prod` branch. The workflow builds the API from `Backend/` and the frontend from `Frontend/`, scans both images with Trivy, pushes tags based on the commit SHA, updates application secrets, applies the service account, deployment, and service, and waits for the rollout. The namespace must already exist from the previous step. Pull requests run the image scans but do not deploy.

To check the deployment from your terminal:

```sh
cd /home/leonel/Capstone-Project-Part-Two
aws eks update-kubeconfig --region "$AWS_REGION" --name eks-capstone-project
kubectl rollout status deployment/leo-transport-app -n "$K8S_NAMESPACE" --timeout=5m
kubectl get pods,services -n "$K8S_NAMESPACE" -o wide
```

The service's `EXTERNAL-IP` column contains the public load balancer DNS name. Open that hostname in a browser. If the rollout fails, inspect pod events and logs:

```sh
cd /home/leonel/Capstone-Project-Part-Two
kubectl get pods -n "$K8S_NAMESPACE"
kubectl get events -n "$K8S_NAMESPACE" --sort-by=.metadata.creationTimestamp
kubectl describe deployment leo-transport-app -n "$K8S_NAMESPACE"
```

### 5. Rebuild after `terraform destroy`

Destroying the infrastructure deletes the RDS database and its enquiry data. This Terraform configuration skips a final database snapshot. From the repository root, remove the AWS environment only when you intend to delete that data:

```sh
cd /home/leonel/Capstone-Project-Part-Two
terraform -chdir=infra destroy
```

This deletes the EKS cluster, database, ECR repository/images, and networking. The S3 state bucket remains. After destroy, recreate everything by repeating steps 2 and 3, then push to `prod` or manually run the GitHub workflow. Re-enter the new database password and endpoint as `DB_PASSWORD` and `DB_HOST` secrets before running the workflow. GitHub Actions will build and push fresh images with a new commit SHA, so the ECR immutable tag rule will not block deployment.

## Repository layout

- `Backend/` — Flask API and backend Dockerfile
- `Frontend/` — static frontend, Nginx config, and frontend Dockerfile
- `infra/` — Terraform for AWS networking, EKS/Fargate, RDS, ECR, and the load balancer controller
- `infra/backend.hcl` — S3 Terraform state backend settings
- `kubernetes/manifests/` — namespace, service account, deployment, and public service templates
- `.github/workflows/deploy.yml` — build, scan, push, and deploy workflow
- `docker-compose.yml` — local development stack

## Application notes

- The frontend and API are containers in the same Kubernetes pod. The public service targets only the frontend port.
- The API stores enquiry rows in RDS MySQL. Local Compose uses a separate local MySQL container.
- `GET /api/enquiries` requires the `ENQUIRIES_READ_TOKEN` bearer token. The token is held in a Kubernetes Secret and a GitHub Actions secret.
