#!/bin/bash
# Claude Code MCP FastMCP Server - AWS CLI EC2 Provisioning Script
# Reason: Provision EC2 instance using AWS CLI (alternative to Terraform)
# Creates full VPC infrastructure, Elastic IP, and EBS data volume
# IMPORTANT: This script is IDEMPOTENT - safe to re-run multiple times
set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }
log_step() { echo -e "${BLUE}[STEP]${NC} $1"; }

# Default values
AWS_PROFILE="${AWS_PROFILE:-default}"
AWS_REGION="${AWS_REGION:-us-west-1}"
INSTANCE_TYPE="${INSTANCE_TYPE:-t3.medium}"
INSTANCE_NAME="${INSTANCE_NAME:-code-mcp}"
KEY_NAME=""  # Will be set to ${INSTANCE_NAME}-key after argument parsing if not specified
REPO_URL="${REPO_URL:-https://github.com/nathankwok/claude-code-mcp.git}"
CLAUDE_TOKEN="${CLAUDE_CODE_OAUTH_TOKEN:-}"  # Claude OAuth token
SKIP_SSO_LOGIN="${SKIP_SSO_LOGIN:-false}"
PRIVATE_KEY_PATH=""  # Will be set after KEY_NAME is determined

# Network configuration
VPC_CIDR="10.0.0.0/16"
SUBNET_CIDR="10.0.1.0/24"

# EBS data volume configuration
DATA_VOLUME_SIZE=10  # GB

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Provision EC2 instance for Claude Code MCP FastMCP server using AWS CLI"
    echo ""
    echo "This script is IDEMPOTENT - safe to re-run. It will:"
    echo "  - Reuse existing VPC infrastructure if found"
    echo "  - Reuse existing EC2 instance if running/stopped"
    echo "  - Create only missing resources"
    echo ""
    echo "Options:"
    echo "  -p, --profile PROFILE      AWS SSO profile name (default: default)"
    echo "  -r, --region REGION        AWS region (default: us-west-1)"
    echo "  -t, --instance-type TYPE   EC2 instance type (default: t3.medium)"
    echo "  -n, --name NAME            Instance name tag (default: code-mcp)"
    echo "  -k, --key-name NAME        SSH key pair name (default: <instance-name>-key)"
    echo "  --repo URL                 GitHub repo URL (default: nathankwok/claude-code-mcp)"
    echo "  --claude-token TOKEN       Claude OAuth token (uses CLAUDE_CODE_OAUTH_TOKEN env var if not specified)"
    echo "  -s, --skip-sso             Skip AWS SSO login prompt"
    echo "  -h, --help                 Show this help message"
    echo ""
    echo "Environment Variables:"
    echo "  AWS_PROFILE                    AWS SSO profile name"
    echo "  AWS_REGION                     AWS region"
    echo "  CLAUDE_CODE_OAUTH_TOKEN        Claude CLI OAuth token"
    echo ""
    echo "Examples:"
    echo "  $0 --profile my-sso-profile --region us-east-1"
    echo "  $0 --repo https://github.com/myuser/claude-code-mcp.git"
    echo "  $0 --claude-token <your-token> --profile my-profile"
    echo ""
}

# Parse command line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -p|--profile)
            AWS_PROFILE="$2"
            shift 2
            ;;
        -r|--region)
            AWS_REGION="$2"
            shift 2
            ;;
        -t|--instance-type)
            INSTANCE_TYPE="$2"
            shift 2
            ;;
        -n|--name)
            INSTANCE_NAME="$2"
            shift 2
            ;;
        -k|--key-name)
            KEY_NAME="$2"
            PRIVATE_KEY_PATH="${HOME}/.ssh/${KEY_NAME}.pem"
            shift 2
            ;;
        --repo)
            REPO_URL="$2"
            shift 2
            ;;
        --claude-token)
            CLAUDE_TOKEN="$2"
            shift 2
            ;;
        -s|--skip-sso)
            SKIP_SSO_LOGIN="true"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            log_error "Unknown option: $1"
            usage
            exit 1
            ;;
    esac
done

# Set KEY_NAME based on INSTANCE_NAME if not explicitly provided
# Reason: Allows key name to automatically match instance name
if [[ -z "${KEY_NAME}" ]]; then
    KEY_NAME="${INSTANCE_NAME}-key"
fi

# Set PRIVATE_KEY_PATH based on final KEY_NAME
PRIVATE_KEY_PATH="${HOME}/.ssh/${KEY_NAME}.pem"

# Derive resource names from instance name
# Reason: All resources use consistent naming for easy identification and cleanup
VPC_NAME="${INSTANCE_NAME}-vpc"
IGW_NAME="${INSTANCE_NAME}-igw"
SUBNET_NAME="${INSTANCE_NAME}-subnet"
RT_NAME="${INSTANCE_NAME}-rt"
SG_NAME="${INSTANCE_NAME}-sg"
EIP_NAME="${INSTANCE_NAME}-eip"
DATA_VOLUME_NAME="${INSTANCE_NAME}-data"

echo ""
echo "╔══════════════════════════════════════════════════════════════════════════════╗"
echo "║        Claude Code MCP FastMCP Server - AWS CLI EC2 Provisioning            ║"
echo "║                         (Idempotent - Safe to Re-run)                        ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""

# Check prerequisites
log_step "Checking prerequisites..."

if ! command -v aws &> /dev/null; then
    log_error "AWS CLI is not installed. Please install AWS CLI v2"
    echo "  Install: https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
    exit 1
fi

log_info "AWS CLI version: $(aws --version | cut -d' ' -f1)"

if ! command -v ssh-keygen &> /dev/null; then
    log_error "ssh-keygen is not installed."
    exit 1
fi

# AWS SSO Login
log_step "Configuring AWS authentication..."
log_info "Using AWS profile: ${AWS_PROFILE}"
log_info "Target region: ${AWS_REGION}"

if [[ "${SKIP_SSO_LOGIN}" != "true" ]]; then
    echo ""
    log_warn "Please ensure you are logged in to AWS SSO."
    echo ""
    read -p "Run 'aws sso login --profile ${AWS_PROFILE}'? [Y/n] " -n 1 -r
    echo ""

    if [[ $REPLY =~ ^[Yy]$ ]] || [[ -z $REPLY ]]; then
        log_info "Starting AWS SSO login..."
        aws sso login --profile "${AWS_PROFILE}"
    fi
fi

# Verify AWS credentials
log_step "Verifying AWS credentials..."
if ! aws sts get-caller-identity --profile "${AWS_PROFILE}" --region "${AWS_REGION}" &> /dev/null; then
    log_error "AWS credentials are not valid. Please run: aws sso login --profile ${AWS_PROFILE}"
    exit 1
fi

AWS_ACCOUNT_ID=$(aws sts get-caller-identity --profile "${AWS_PROFILE}" --region "${AWS_REGION}" --query 'Account' --output text)
AWS_USER=$(aws sts get-caller-identity --profile "${AWS_PROFILE}" --region "${AWS_REGION}" --query 'Arn' --output text | rev | cut -d'/' -f1 | rev)
log_info "Authenticated as: ${AWS_USER} in account ${AWS_ACCOUNT_ID}"

# =============================================================================
# SSH KEY PAIR (IDEMPOTENT)
# =============================================================================
log_step "Managing SSH key pair..."
if [[ -f "${PRIVATE_KEY_PATH}" ]]; then
    log_info "SSH key already exists at ${PRIVATE_KEY_PATH}"
else
    log_info "Generating new SSH key pair..."
    mkdir -p "${HOME}/.ssh"
    ssh-keygen -t rsa -b 4096 -f "${PRIVATE_KEY_PATH}" -N "" -q
    chmod 600 "${PRIVATE_KEY_PATH}"
    log_info "Generated SSH key pair at ${PRIVATE_KEY_PATH}"
fi

# Import key pair to AWS (delete and recreate to ensure consistency)
log_step "Importing key pair to AWS..."
aws ec2 delete-key-pair --key-name "${KEY_NAME}" --profile "${AWS_PROFILE}" --region "${AWS_REGION}" 2>/dev/null || true

aws ec2 import-key-pair \
    --key-name "${KEY_NAME}" \
    --public-key-material fileb://"${PRIVATE_KEY_PATH}.pub" \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" \
    --output text > /dev/null

log_info "Key pair '${KEY_NAME}' imported to AWS"

# =============================================================================
# VPC (IDEMPOTENT)
# =============================================================================
log_step "Checking for existing VPC..."
VPC_ID=$(aws ec2 describe-vpcs \
    --filters "Name=tag:Name,Values=${VPC_NAME}" \
    --query 'Vpcs[0].VpcId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

if [[ -z "${VPC_ID}" ]] || [[ "${VPC_ID}" == "None" ]]; then
    log_step "Creating VPC..."
    VPC_ID=$(aws ec2 create-vpc \
        --cidr-block "${VPC_CIDR}" \
        --query 'Vpc.VpcId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    aws ec2 create-tags \
        --resources "${VPC_ID}" \
        --tags Key=Name,Value="${VPC_NAME}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}"

    # Enable DNS support - idempotent (safe to call multiple times)
    aws ec2 modify-vpc-attribute --vpc-id "${VPC_ID}" --enable-dns-hostnames \
        --profile "${AWS_PROFILE}" --region "${AWS_REGION}"
    aws ec2 modify-vpc-attribute --vpc-id "${VPC_ID}" --enable-dns-support \
        --profile "${AWS_PROFILE}" --region "${AWS_REGION}"

    log_info "Created VPC: ${VPC_ID}"
else
    log_info "Reusing existing VPC: ${VPC_ID}"
    # Ensure DNS attributes are set (idempotent)
    aws ec2 modify-vpc-attribute --vpc-id "${VPC_ID}" --enable-dns-hostnames \
        --profile "${AWS_PROFILE}" --region "${AWS_REGION}" 2>/dev/null || true
    aws ec2 modify-vpc-attribute --vpc-id "${VPC_ID}" --enable-dns-support \
        --profile "${AWS_PROFILE}" --region "${AWS_REGION}" 2>/dev/null || true
fi

# =============================================================================
# INTERNET GATEWAY (IDEMPOTENT)
# =============================================================================
log_step "Checking for existing Internet Gateway..."
IGW_ID=$(aws ec2 describe-internet-gateways \
    --filters "Name=tag:Name,Values=${IGW_NAME}" \
    --query 'InternetGateways[0].InternetGatewayId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

if [[ -z "${IGW_ID}" ]] || [[ "${IGW_ID}" == "None" ]]; then
    log_step "Creating Internet Gateway..."
    IGW_ID=$(aws ec2 create-internet-gateway \
        --query 'InternetGateway.InternetGatewayId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    aws ec2 create-tags \
        --resources "${IGW_ID}" \
        --tags Key=Name,Value="${IGW_NAME}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}"

    log_info "Created Internet Gateway: ${IGW_ID}"
else
    log_info "Reusing existing Internet Gateway: ${IGW_ID}"
fi

# IDEMPOTENT: Attach IGW to VPC (check if already attached)
IGW_VPC=$(aws ec2 describe-internet-gateways \
    --internet-gateway-ids "${IGW_ID}" \
    --query 'InternetGateways[0].Attachments[0].VpcId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

if [[ "${IGW_VPC}" != "${VPC_ID}" ]]; then
    log_step "Attaching Internet Gateway to VPC..."
    aws ec2 attach-internet-gateway \
        --internet-gateway-id "${IGW_ID}" \
        --vpc-id "${VPC_ID}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || true
    log_info "Attached Internet Gateway to VPC"
else
    log_info "Internet Gateway already attached to VPC"
fi

# =============================================================================
# SUBNET (IDEMPOTENT)
# =============================================================================
log_step "Checking for existing subnet..."
SUBNET_ID=$(aws ec2 describe-subnets \
    --filters "Name=tag:Name,Values=${SUBNET_NAME}" \
    --query 'Subnets[0].SubnetId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

if [[ -z "${SUBNET_ID}" ]] || [[ "${SUBNET_ID}" == "None" ]]; then
    log_step "Creating public subnet..."

    # Get first available AZ
    AZ=$(aws ec2 describe-availability-zones \
        --filters "Name=state,Values=available" \
        --query 'AvailabilityZones[0].ZoneName' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    SUBNET_ID=$(aws ec2 create-subnet \
        --vpc-id "${VPC_ID}" \
        --cidr-block "${SUBNET_CIDR}" \
        --availability-zone "${AZ}" \
        --query 'Subnet.SubnetId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    aws ec2 create-tags \
        --resources "${SUBNET_ID}" \
        --tags Key=Name,Value="${SUBNET_NAME}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}"

    # Enable auto-assign public IP - idempotent
    aws ec2 modify-subnet-attribute \
        --subnet-id "${SUBNET_ID}" \
        --map-public-ip-on-launch \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}"

    log_info "Created subnet: ${SUBNET_ID} in ${AZ}"
else
    log_info "Reusing existing subnet: ${SUBNET_ID}"

    # Get AZ from existing subnet (needed for EBS volume)
    AZ=$(aws ec2 describe-subnets \
        --subnet-ids "${SUBNET_ID}" \
        --query 'Subnets[0].AvailabilityZone' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    log_info "Subnet in availability zone: ${AZ}"
fi

# =============================================================================
# ROUTE TABLE (IDEMPOTENT)
# =============================================================================
log_step "Checking for existing route table..."
RT_ID=$(aws ec2 describe-route-tables \
    --filters "Name=tag:Name,Values=${RT_NAME}" \
    --query 'RouteTables[0].RouteTableId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

if [[ -z "${RT_ID}" ]] || [[ "${RT_ID}" == "None" ]]; then
    log_step "Creating route table..."
    RT_ID=$(aws ec2 create-route-table \
        --vpc-id "${VPC_ID}" \
        --query 'RouteTable.RouteTableId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    aws ec2 create-tags \
        --resources "${RT_ID}" \
        --tags Key=Name,Value="${RT_NAME}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}"

    log_info "Created route table: ${RT_ID}"
else
    log_info "Reusing existing route table: ${RT_ID}"
fi

# IDEMPOTENT: Add route to internet gateway (ignore error if exists)
log_info "Ensuring route to Internet Gateway..."
aws ec2 create-route \
    --route-table-id "${RT_ID}" \
    --destination-cidr-block 0.0.0.0/0 \
    --gateway-id "${IGW_ID}" \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || log_info "Route to IGW already exists"

# IDEMPOTENT: Associate route table with subnet (check if already associated)
EXISTING_ASSOC=$(aws ec2 describe-route-tables \
    --route-table-ids "${RT_ID}" \
    --query "RouteTables[0].Associations[?SubnetId=='${SUBNET_ID}'].RouteTableAssociationId" \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "")

if [[ -z "${EXISTING_ASSOC}" ]] || [[ "${EXISTING_ASSOC}" == "None" ]]; then
    log_step "Associating route table with subnet..."
    aws ec2 associate-route-table \
        --route-table-id "${RT_ID}" \
        --subnet-id "${SUBNET_ID}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" > /dev/null
    log_info "Route table associated with subnet"
else
    log_info "Route table already associated with subnet"
fi

# =============================================================================
# SECURITY GROUP (IDEMPOTENT)
# =============================================================================
log_step "Checking for existing security group..."
SG_ID=$(aws ec2 describe-security-groups \
    --filters "Name=group-name,Values=${SG_NAME}" "Name=vpc-id,Values=${VPC_ID}" \
    --query 'SecurityGroups[0].GroupId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

if [[ -z "${SG_ID}" ]] || [[ "${SG_ID}" == "None" ]]; then
    log_step "Creating security group..."
    SG_ID=$(aws ec2 create-security-group \
        --group-name "${SG_NAME}" \
        --description "Security group for Claude Code MCP FastMCP server" \
        --vpc-id "${VPC_ID}" \
        --query 'GroupId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    aws ec2 create-tags \
        --resources "${SG_ID}" \
        --tags Key=Name,Value="${SG_NAME}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}"

    log_info "Created security group: ${SG_ID}"
else
    log_info "Reusing existing security group: ${SG_ID}"
fi

# IDEMPOTENT: Add ingress rules (ignore errors if rules already exist)
log_info "Ensuring security group rules..."
aws ec2 authorize-security-group-ingress \
    --group-id "${SG_ID}" \
    --protocol tcp \
    --port 22 \
    --cidr 0.0.0.0/0 \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || log_info "SSH rule (port 22) already exists"

aws ec2 authorize-security-group-ingress \
    --group-id "${SG_ID}" \
    --protocol tcp \
    --port 3000 \
    --cidr 0.0.0.0/0 \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || log_info "HTTP rule (port 3000) already exists"

# =============================================================================
# ELASTIC IP (IDEMPOTENT)
# =============================================================================
log_step "Checking for existing Elastic IP..."
ALLOCATION_ID=$(aws ec2 describe-addresses \
    --filters "Name=tag:Name,Values=${EIP_NAME}" \
    --query 'Addresses[0].AllocationId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

if [[ -z "${ALLOCATION_ID}" ]] || [[ "${ALLOCATION_ID}" == "None" ]]; then
    log_step "Allocating Elastic IP..."
    ALLOCATION_ID=$(aws ec2 allocate-address \
        --domain vpc \
        --query 'AllocationId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    aws ec2 create-tags \
        --resources "${ALLOCATION_ID}" \
        --tags Key=Name,Value="${EIP_NAME}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}"

    log_info "Allocated Elastic IP: ${ALLOCATION_ID}"
else
    log_info "Reusing existing Elastic IP: ${ALLOCATION_ID}"
fi

# Get the public IP address
PUBLIC_IP=$(aws ec2 describe-addresses \
    --allocation-ids "${ALLOCATION_ID}" \
    --query 'Addresses[0].PublicIp' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}")

log_info "Elastic IP address: ${PUBLIC_IP}"

# =============================================================================
# EC2 INSTANCE (IDEMPOTENT)
# =============================================================================
log_step "Checking for existing EC2 instance..."
INSTANCE_ID=$(aws ec2 describe-instances \
    --filters \
        "Name=tag:Name,Values=${INSTANCE_NAME}" \
        "Name=instance-state-name,Values=running,pending,stopped" \
    --query 'Reservations[0].Instances[0].InstanceId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

if [[ -z "${INSTANCE_ID}" ]] || [[ "${INSTANCE_ID}" == "None" ]]; then
    # Get latest Ubuntu 22.04 AMI
    log_step "Finding Ubuntu 22.04 AMI..."
    AMI_ID=$(aws ec2 describe-images \
        --owners 099720109477 \
        --filters \
            "Name=name,Values=ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*" \
            "Name=virtualization-type,Values=hvm" \
            "Name=architecture,Values=x86_64" \
        --query 'sort_by(Images, &CreationDate)[-1].ImageId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    log_info "Using AMI: ${AMI_ID}"

    # Create user-data script with idempotent EBS mounting
    log_step "Preparing user-data script..."
    USER_DATA=$(cat <<'USERDATA_EOF'
#!/bin/bash
set -e
exec > >(tee /var/log/claude-code-mcp-install.log) 2>&1
echo "=== Installation started at $(date) ==="

# =============================================================================
# IDEMPOTENT: Wait for and mount EBS data volume
# =============================================================================
echo "Waiting for data volume..."
TIMEOUT=60
COUNTER=0
while [ ! -e /dev/xvdf ] && [ ! -e /dev/nvme1n1 ] && [ $COUNTER -lt $TIMEOUT ]; do
    sleep 1
    COUNTER=$((COUNTER + 1))
done

# Determine device name (varies by instance type)
# Reason: Nitro instances use nvme device names, older instances use xvd
if [ -e /dev/nvme1n1 ]; then
    DATA_DEVICE="/dev/nvme1n1"
elif [ -e /dev/xvdf ]; then
    DATA_DEVICE="/dev/xvdf"
else
    echo "WARNING: Data volume not found after ${TIMEOUT}s, skipping mount"
    DATA_DEVICE=""
fi

if [ -n "${DATA_DEVICE}" ]; then
    echo "Found data device: ${DATA_DEVICE}"

    # IDEMPOTENT: Check if volume needs formatting (only format if no filesystem)
    if ! blkid "${DATA_DEVICE}" &>/dev/null; then
        echo "Formatting data volume..."
        mkfs.ext4 -L workspace "${DATA_DEVICE}"
    else
        echo "Data volume already formatted"
    fi

    # IDEMPOTENT: Create mount point if not exists
    mkdir -p /workspace

    # IDEMPOTENT: Check if already mounted
    if ! mountpoint -q /workspace; then
        echo "Mounting data volume..."
        mount "${DATA_DEVICE}" /workspace
    else
        echo "Data volume already mounted"
    fi

    # IDEMPOTENT: Add to fstab only if not already present
    if ! grep -q "LABEL=workspace" /etc/fstab; then
        echo "Adding to fstab..."
        echo "LABEL=workspace /workspace ext4 defaults,nofail 0 2" >> /etc/fstab
    fi

    echo "Data volume mounted at /workspace"
else
    # Create /workspace directory even without EBS
    mkdir -p /workspace
fi

# =============================================================================
# Install dependencies and run install script
# =============================================================================
apt-get update
apt-get install -y git

# Clone repository
USERDATA_EOF
)

    # Append the variable parts
    USER_DATA="${USER_DATA}
git clone ${REPO_URL} /tmp/claude-code-mcp

# Run install script
chmod +x /tmp/claude-code-mcp/deployment/scripts/install-fastmcp.sh
# Reason: Set CLAUDE_CODE_OAUTH_TOKEN environment variable for the install script
export CLAUDE_CODE_OAUTH_TOKEN=\"${CLAUDE_TOKEN}\"
/tmp/claude-code-mcp/deployment/scripts/install-fastmcp.sh

echo \"=== Installation completed at \$(date) ===\"
"

    # Launch EC2 instance
    log_step "Launching EC2 instance..."
    INSTANCE_ID=$(aws ec2 run-instances \
        --image-id "${AMI_ID}" \
        --instance-type "${INSTANCE_TYPE}" \
        --key-name "${KEY_NAME}" \
        --security-group-ids "${SG_ID}" \
        --subnet-id "${SUBNET_ID}" \
        --user-data "${USER_DATA}" \
        --block-device-mappings '[{"DeviceName":"/dev/sda1","Ebs":{"VolumeSize":15,"VolumeType":"gp3","DeleteOnTermination":true,"Encrypted":true}}]' \
        --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${INSTANCE_NAME}}]" \
        --query 'Instances[0].InstanceId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    log_info "Launched instance: ${INSTANCE_ID}"

    # Wait for instance to be running
    log_step "Waiting for instance to be running..."
    aws ec2 wait instance-running \
        --instance-ids "${INSTANCE_ID}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}"

    log_info "Instance is running"
else
    log_info "Reusing existing instance: ${INSTANCE_ID}"

    # Check instance state
    INSTANCE_STATE=$(aws ec2 describe-instances \
        --instance-ids "${INSTANCE_ID}" \
        --query 'Reservations[0].Instances[0].State.Name' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    if [[ "${INSTANCE_STATE}" == "stopped" ]]; then
        log_step "Starting stopped instance..."
        aws ec2 start-instances \
            --instance-ids "${INSTANCE_ID}" \
            --profile "${AWS_PROFILE}" \
            --region "${AWS_REGION}" > /dev/null

        log_step "Waiting for instance to be running..."
        aws ec2 wait instance-running \
            --instance-ids "${INSTANCE_ID}" \
            --profile "${AWS_PROFILE}" \
            --region "${AWS_REGION}"
        log_info "Instance started"
    else
        log_info "Instance state: ${INSTANCE_STATE}"
    fi
fi

# =============================================================================
# EBS DATA VOLUME (IDEMPOTENT)
# =============================================================================
log_step "Checking for existing data volume..."
DATA_VOLUME_ID=$(aws ec2 describe-volumes \
    --filters "Name=tag:Name,Values=${DATA_VOLUME_NAME}" \
    --query 'Volumes[0].VolumeId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

if [[ -z "${DATA_VOLUME_ID}" ]] || [[ "${DATA_VOLUME_ID}" == "None" ]]; then
    log_step "Creating EBS data volume (${DATA_VOLUME_SIZE}GB)..."
    DATA_VOLUME_ID=$(aws ec2 create-volume \
        --availability-zone "${AZ}" \
        --size "${DATA_VOLUME_SIZE}" \
        --volume-type gp3 \
        --encrypted \
        --tag-specifications "ResourceType=volume,Tags=[{Key=Name,Value=${DATA_VOLUME_NAME}}]" \
        --query 'VolumeId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    log_info "Created data volume: ${DATA_VOLUME_ID}"

    # Wait for volume to be available
    log_step "Waiting for volume to be available..."
    aws ec2 wait volume-available \
        --volume-ids "${DATA_VOLUME_ID}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}"
else
    log_info "Reusing existing data volume: ${DATA_VOLUME_ID}"
fi

# IDEMPOTENT: Check if volume is already attached to this instance
ATTACH_STATE=$(aws ec2 describe-volumes \
    --volume-ids "${DATA_VOLUME_ID}" \
    --query 'Volumes[0].Attachments[0].State' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

ATTACH_INSTANCE=$(aws ec2 describe-volumes \
    --volume-ids "${DATA_VOLUME_ID}" \
    --query 'Volumes[0].Attachments[0].InstanceId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

if [[ "${ATTACH_STATE}" == "attached" ]] && [[ "${ATTACH_INSTANCE}" == "${INSTANCE_ID}" ]]; then
    log_info "Data volume already attached to instance"
else
    log_step "Attaching data volume to instance..."

    # Wait a moment for instance to be fully ready
    sleep 5

    aws ec2 attach-volume \
        --volume-id "${DATA_VOLUME_ID}" \
        --instance-id "${INSTANCE_ID}" \
        --device /dev/xvdf \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" > /dev/null

    log_info "Attached data volume to instance"

    # Set delete on termination to FALSE
    # Reason: Data volume should persist across instance terminations for data preservation
    # Use terminate-ec2.sh without --keep-data to explicitly delete the volume
    log_info "Data volume will persist after instance termination (DeleteOnTermination=false)"
    aws ec2 modify-instance-attribute \
        --instance-id "${INSTANCE_ID}" \
        --block-device-mappings "[{\"DeviceName\":\"/dev/xvdf\",\"Ebs\":{\"DeleteOnTermination\":false}}]" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}"
fi

# =============================================================================
# ELASTIC IP ASSOCIATION (IDEMPOTENT)
# =============================================================================
log_step "Associating Elastic IP with instance..."
# This is safe to call multiple times - it will reassociate if needed
aws ec2 associate-address \
    --instance-id "${INSTANCE_ID}" \
    --allocation-id "${ALLOCATION_ID}" \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" > /dev/null

log_info "Elastic IP ${PUBLIC_IP} associated with instance"

# =============================================================================
# SAVE PROVISIONING STATE
# =============================================================================
STATE_FILE="$(dirname "$0")/../provision-state.json"
log_step "Saving provisioning state to ${STATE_FILE}..."

cat > "${STATE_FILE}" << EOF
{
  "provisioned_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "region": "${AWS_REGION}",
  "instance_name": "${INSTANCE_NAME}",
  "resources": {
    "vpc_id": "${VPC_ID}",
    "igw_id": "${IGW_ID}",
    "subnet_id": "${SUBNET_ID}",
    "route_table_id": "${RT_ID}",
    "security_group_id": "${SG_ID}",
    "key_name": "${KEY_NAME}",
    "instance_id": "${INSTANCE_ID}",
    "data_volume_id": "${DATA_VOLUME_ID}",
    "elastic_ip_allocation_id": "${ALLOCATION_ID}",
    "public_ip": "${PUBLIC_IP}"
  },
  "config": {
    "vpc_cidr": "${VPC_CIDR}",
    "subnet_cidr": "${SUBNET_CIDR}",
    "availability_zone": "${AZ}",
    "instance_type": "${INSTANCE_TYPE}",
    "data_volume_size_gb": ${DATA_VOLUME_SIZE},
    "private_key_path": "${PRIVATE_KEY_PATH}"
  }
}
EOF

log_info "State saved to ${STATE_FILE}"

# =============================================================================
# OUTPUT SUMMARY
# =============================================================================
echo ""
echo "╔══════════════════════════════════════════════════════════════════════════════╗"
echo "║                         EC2 Provisioning Complete!                            ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""
echo "  Instance ID:     ${INSTANCE_ID}"
echo "  Public IP:       ${PUBLIC_IP} (Elastic IP - static)"
echo "  Instance Type:   ${INSTANCE_TYPE}"
echo "  Region:          ${AWS_REGION}"
echo "  Data Volume:     ${DATA_VOLUME_ID} (${DATA_VOLUME_SIZE}GB at /workspace)"
echo ""
echo "  SSH Command:     ssh -i ${PRIVATE_KEY_PATH} ubuntu@${PUBLIC_IP}"
echo ""
log_warn "Note: Installation takes 2-3 minutes after boot."
echo ""
echo "  Check health:    curl http://${PUBLIC_IP}:3000/health"
echo "  View logs:       ssh -i ${PRIVATE_KEY_PATH} ubuntu@${PUBLIC_IP} 'sudo journalctl -u claude-code-fastmcp -f'"
echo "  Install log:     ssh -i ${PRIVATE_KEY_PATH} ubuntu@${PUBLIC_IP} 'sudo cat /var/log/claude-code-mcp-install.log'"
echo ""
echo "  API Key:         ssh -i ${PRIVATE_KEY_PATH} ubuntu@${PUBLIC_IP} 'sudo cat /etc/claude-code-mcp/fastmcp.env | grep API_KEY'"
echo ""
if [ -z "${CLAUDE_TOKEN}" ]; then
    log_warn "=== Claude CLI Authentication Required ==="
    echo "  CLAUDE_CODE_OAUTH_TOKEN was not provided."
    echo "  After installation completes, SSH in and authenticate Claude:"
    echo "    ssh -i ${PRIVATE_KEY_PATH} ubuntu@${PUBLIC_IP}"
    echo "    sudo -u claude claude"
    echo ""
    echo "  Or set the token in the environment file:"
    echo "    ssh -i ${PRIVATE_KEY_PATH} ubuntu@${PUBLIC_IP}"
    echo "    sudo nano /etc/claude-code-mcp/fastmcp.env  # Add CLAUDE_CODE_OAUTH_TOKEN=your-token"
    echo "    sudo systemctl restart claude-code-fastmcp"
else
    log_info "=== Claude CLI Authentication ==="
    echo "  CLAUDE_CODE_OAUTH_TOKEN has been configured - no manual authentication needed!"
fi
echo ""
log_info "State file saved to: ${STATE_FILE}"
echo ""
log_info "To terminate this instance and ALL infrastructure, run:"
echo "  ./deployment/scripts/terminate-ec2.sh --profile ${AWS_PROFILE} --region ${AWS_REGION} --name ${INSTANCE_NAME}"
echo ""

log_info "Provisioning script completed successfully!"
