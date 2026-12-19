# Leo's Transport application

A Flask API and Nginx frontend. Enquiries are held in API memory and are lost when the API restarts. The app can run locally with Docker Compose or on Amazon EKS. AWS infrastructure (VPC, EKS, ECR, and the AWS Load Balancer Controller) is provisioned with Terraform in infra/; Kubernetes resources are in kubernetes/manifests/.

## Prerequisites

- Docker and Docker Compose for local development
- For EKS: AWS CLI, Terraform 1.10+, kubectl, and envsubst (provided by gettext)
- An AWS identity with permissions to provision the infrastructure, push to ECR, and access the EKS cluster

## Local development

Build the API and frontend images, then start both containers from the repository root:

docker compose build
docker compose up -d
docker compose ps

Open http://localhost:8080. To follow logs or stop the local stack:

docker compose logs -f
docker compose down

## Deploy to Amazon EKS

This guide uses ECR repository ecr-capstone-project-2, EKS in eu-west-2, the S3 state bucket configured in infra/backend.hcl, and cluster eks-capstone-project. The existing repository already contains backend-v1 and frontend-v1; Terraform must import it into state before applying.

### Prerequisites and configuration

Install AWS CLI, Terraform 1.10 or newer, Docker with Compose, kubectl, and envsubst (from gettext). Configure AWS credentials for an identity that can manage the infrastructure, ECR, and EKS. Use one of these methods.

For AWS CLI credentials:

aws configure
aws sts get-caller-identity

Set DEPLOYMENT_ROLE_ARN to the IAM role that should receive Kubernetes cluster administrator access. Before applying, restrict the EKS public API endpoint CIDR in infra/main.tf from 0.0.0.0/0 to your trusted public IP range.

Terraform defaults to Kubernetes 1.36, which is in EKS standard support. Check the EKS Kubernetes version lifecycle before choosing a different version.

export AWS_REGION=eu-west-2
export DEPLOYMENT_ROLE_ARN=arn:aws:iam::258063471393:user/leonel
export ENVIRONMENT=prod
export K8S_NAMESPACE="leo-transport-$ENVIRONMENT"
export TF_VAR_aws_region="$AWS_REGION"
export TF_VAR_deployment_role_arn="$DEPLOYMENT_ROLE_ARN"

aws sts get-caller-identity

### 1. Initialize Terraform

The backend bucket is configured in infra/backend.hcl. Create and secure it, then initialize the infrastructure Terraform directory:

./infra/setup-backend.sh

The script is safe to rerun when the bucket already exists. It initializes Terraform using the checked-in backend configuration.

### 2. Create or adopt the ECR repository

For this AWS account, the ECR repository already exists. Confirm it and its tags:

aws ecr describe-repositories --region "$AWS_REGION" \
  --repository-names ecr-capstone-project-2
aws ecr describe-images --region "$AWS_REGION" \
  --repository-name ecr-capstone-project-2 \
  --query 'imageDetails[].imageTags[]' --output table

If setting up a fresh account with no repository, either let the main Terraform apply create it (recommended), or create it explicitly with AWS CLI:

aws ecr create-repository \
  --repository-name ecr-capstone-project-2 \
  --region "$AWS_REGION" \
  --image-tag-mutability IMMUTABLE \
  --image-scanning-configuration scanOnPush=true \
  --encryption-configuration encryptionType=AES256

When the repository already exists or you created it with AWS CLI, import it before applying. This prevents Terraform from trying to create a duplicate:

terraform  import \
  aws_ecr_repository.application ecr-capstone-project-2
  

If aws_ecr_repository.application is already in the main Terraform state, skip the import command. Review the plan; it should retain the imported repository and create or update its lifecycle policy. Stop if Terraform proposes replacing or deleting the repository.

terraform  plan
terraform  apply

Terraform creates the VPC, EKS cluster, Fargate profiles, AWS Load Balancer Controller with an IRSA role, ECR repository (when absent), and ECR lifecycle policy. It tags public subnets for internet-facing load balancer discovery and grants the deployment role cluster administrator access. The controller provisions the NLB declared by the Kubernetes Service. Review the plan and infrastructure costs before confirming apply.

### 3. Log in to ECR, build, tag, and push images

Get the repository URL created or imported by Terraform, then log Docker in to ECR:

export ECR_REPOSITORY_URL="$(terraform output -raw repository_url)"
export ECR_REGISTRY="${ECR_REPOSITORY_URL%%/*}"

aws ecr get-login-password --region "$AWS_REGION" \
  | docker login --username AWS --password-stdin "$ECR_REGISTRY"

The existing backend-v1 and frontend-v1 images are already pushed, so you can deploy them as described in the next step without rebuilding. To build and push a new version, use a new tag because the repository uses immutable tags:

export IMAGE_TAG=v2
docker build -t "$ECR_REPOSITORY_URL:backend-$IMAGE_TAG" ./Backend
docker push "$ECR_REPOSITORY_URL:backend-$IMAGE_TAG"
docker build -t "$ECR_REPOSITORY_URL:frontend-$IMAGE_TAG" ./Frontend
docker push "$ECR_REPOSITORY_URL:frontend-$IMAGE_TAG"

If you push v2, change the two image tags in kubernetes/manifests/deployment.yml to backend-v2 and frontend-v2 before deploying. The checked-in manifest currently selects the existing v1 tags.

### 4. Configure kubectl and deploy the images

Configure kubectl for the new cluster, then apply the Kubernetes resources:

aws eks update-kubeconfig --region "$AWS_REGION" \
  --name "$(terraform output -raw cluster_name)"                            or aws eks update-kubeconfig --region eu-west-2 --name eks-capstone-project

envsubst < kubernetes/manifests/namespace.yml | kubectl apply -f -
envsubst < kubernetes/manifests/deployment.yml | kubectl apply -f -
envsubst < kubernetes/manifests/service.yml | kubectl apply -f -


kubectl rollout status deployment/leo-transport-app --namespace "$K8S_NAMESPACE"
kubectl get pods,services --namespace "$K8S_NAMESPACE"

Wait for the Service address to be assigned:

kubectl get service leo-transport-web --namespace "$K8S_NAMESPACE" --watch

Open the Service's external hostname in a browser. The frontend proxies /api requests to the API container in each Pod. Enquiry data lives only in API memory and is lost when its Pod restarts.

### Updating an image

Build and push both images with a new immutable tag as described above, update both image tags in kubernetes/manifests/deployment.yml, then apply the Deployment and wait for the rollout:

envsubst < kubernetes/manifests/deployment.yml | kubectl apply -f -
kubectl rollout status deployment/leo-transport-app --namespace "$K8S_NAMESPACE"

### Remove the application

kubectl delete namespace "$K8S_NAMESPACE"

To remove AWS infrastructure, run terraform -chdir=infra destroy with the same backend configuration and variables used to provision it. The Terraform state bucket is separate and is not deleted automatically.

## Repository layout

- Backend/ — Flask API and container image
- Frontend/ — static frontend, Nginx config, and container image
- kubernetes/manifests/namespace.yml — production namespace
- kubernetes/manifests/deployment.yml — API and frontend Pods
- kubernetes/manifests/service.yml — public HTTP load balancer
- infra/ — production Terraform for AWS networking, EKS, and ECR
- docker-compose.yml — local development stack
