#!/bin/bash
# Claude Code MCP FastMCP Server - AWS CLI EC2 Provisioning Script
# Reason: Provision EC2 instance using AWS CLI (alternative to Terraform)
# Uses default VPC, creates security group, generates SSH key pair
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
AWS_REGION="${AWS_REGION:-us-west-2}"
INSTANCE_TYPE="${INSTANCE_TYPE:-t3.medium}"
INSTANCE_NAME="${INSTANCE_NAME:-claude-code-mcp}"
KEY_NAME="${KEY_NAME:-claude-code-mcp-key}"
REPO_URL="${REPO_URL:-https://github.com/nathankwok/claude-code-mcp.git}"
SKIP_SSO_LOGIN="${SKIP_SSO_LOGIN:-false}"
PRIVATE_KEY_PATH="${HOME}/.ssh/${KEY_NAME}.pem"

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Provision EC2 instance for Claude Code MCP FastMCP server using AWS CLI"
    echo ""
    echo "Options:"
    echo "  -p, --profile PROFILE      AWS SSO profile name (default: default)"
    echo "  -r, --region REGION        AWS region (default: us-west-2)"
    echo "  -t, --instance-type TYPE   EC2 instance type (default: t3.medium)"
    echo "  -n, --name NAME            Instance name tag (default: claude-code-mcp)"
    echo "  -k, --key-name NAME        SSH key pair name (default: claude-code-mcp-key)"
    echo "  --repo URL                 GitHub repo URL (default: nathankwok/claude-code-mcp)"
    echo "  -s, --skip-sso             Skip AWS SSO login prompt"
    echo "  -h, --help                 Show this help message"
    echo ""
    echo "Environment Variables:"
    echo "  AWS_PROFILE                AWS SSO profile name"
    echo "  AWS_REGION                 AWS region"
    echo ""
    echo "Examples:"
    echo "  $0 --profile my-sso-profile --region us-east-1"
    echo "  $0 --repo https://github.com/myuser/claude-code-mcp.git"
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

echo ""
echo "╔══════════════════════════════════════════════════════════════════════════════╗"
echo "║        Claude Code MCP FastMCP Server - AWS CLI EC2 Provisioning            ║"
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

# Generate SSH key pair
log_step "Generating SSH key pair..."
if [[ -f "${PRIVATE_KEY_PATH}" ]]; then
    log_warn "SSH key already exists at ${PRIVATE_KEY_PATH}"
    read -p "Overwrite existing key? [y/N] " -n 1 -r
    echo ""
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "Using existing key"
    else
        rm -f "${PRIVATE_KEY_PATH}" "${PRIVATE_KEY_PATH}.pub"
        ssh-keygen -t rsa -b 4096 -f "${PRIVATE_KEY_PATH}" -N "" -q
        chmod 600 "${PRIVATE_KEY_PATH}"
        log_info "Generated new SSH key pair"
    fi
else
    mkdir -p "${HOME}/.ssh"
    ssh-keygen -t rsa -b 4096 -f "${PRIVATE_KEY_PATH}" -N "" -q
    chmod 600 "${PRIVATE_KEY_PATH}"
    log_info "Generated SSH key pair at ${PRIVATE_KEY_PATH}"
fi

# Import key pair to AWS
log_step "Importing key pair to AWS..."
# Reason: Delete existing key pair if it exists (ignore errors if it doesn't)
aws ec2 delete-key-pair --key-name "${KEY_NAME}" --profile "${AWS_PROFILE}" --region "${AWS_REGION}" 2>/dev/null || true

aws ec2 import-key-pair \
    --key-name "${KEY_NAME}" \
    --public-key-material fileb://"${PRIVATE_KEY_PATH}.pub" \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" \
    --output text > /dev/null

log_info "Key pair '${KEY_NAME}' imported to AWS"

# Get default VPC
log_step "Finding default VPC..."
VPC_ID=$(aws ec2 describe-vpcs \
    --filters "Name=isDefault,Values=true" \
    --query 'Vpcs[0].VpcId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}")

if [[ -z "${VPC_ID}" ]] || [[ "${VPC_ID}" == "None" ]]; then
    log_error "No default VPC found. Please create a default VPC or use Terraform deployment."
    exit 1
fi

log_info "Using default VPC: ${VPC_ID}"

# Get first subnet in default VPC
SUBNET_ID=$(aws ec2 describe-subnets \
    --filters "Name=vpc-id,Values=${VPC_ID}" \
    --query 'Subnets[0].SubnetId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}")

log_info "Using subnet: ${SUBNET_ID}"

# Create security group
log_step "Creating security group..."
SG_NAME="${INSTANCE_NAME}-sg"

# Reason: Delete existing security group if it exists (ignore errors if it doesn't)
EXISTING_SG=$(aws ec2 describe-security-groups \
    --filters "Name=group-name,Values=${SG_NAME}" "Name=vpc-id,Values=${VPC_ID}" \
    --query 'SecurityGroups[0].GroupId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

if [[ "${EXISTING_SG}" != "None" ]] && [[ -n "${EXISTING_SG}" ]]; then
    log_warn "Security group '${SG_NAME}' already exists (${EXISTING_SG}), reusing it"
    SG_ID="${EXISTING_SG}"
else
    SG_ID=$(aws ec2 create-security-group \
        --group-name "${SG_NAME}" \
        --description "Security group for Claude Code MCP FastMCP server" \
        --vpc-id "${VPC_ID}" \
        --query 'GroupId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}")

    log_info "Created security group: ${SG_ID}"

    # Add ingress rules
    log_info "Adding SSH rule (port 22)..."
    aws ec2 authorize-security-group-ingress \
        --group-id "${SG_ID}" \
        --protocol tcp \
        --port 22 \
        --cidr 0.0.0.0/0 \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" > /dev/null

    log_info "Adding FastMCP rule (port 3000)..."
    aws ec2 authorize-security-group-ingress \
        --group-id "${SG_ID}" \
        --protocol tcp \
        --port 3000 \
        --cidr 0.0.0.0/0 \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" > /dev/null
fi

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

# Create user-data script
log_step "Preparing user-data script..."
USER_DATA=$(cat <<EOF
#!/bin/bash
set -e
exec > >(tee /var/log/claude-code-mcp-install.log) 2>&1
echo "=== Installation started at \$(date) ==="

# Install git
apt-get update
apt-get install -y git

# Clone repository
git clone ${REPO_URL} /tmp/claude-code-mcp

# Run install script
chmod +x /tmp/claude-code-mcp/deployment/scripts/install-fastmcp.sh
/tmp/claude-code-mcp/deployment/scripts/install-fastmcp.sh

echo "=== Installation completed at \$(date) ==="
EOF
)

# Launch EC2 instance
log_step "Launching EC2 instance..."
INSTANCE_ID=$(aws ec2 run-instances \
    --image-id "${AMI_ID}" \
    --instance-type "${INSTANCE_TYPE}" \
    --key-name "${KEY_NAME}" \
    --security-group-ids "${SG_ID}" \
    --subnet-id "${SUBNET_ID}" \
    --associate-public-ip-address \
    --user-data "${USER_DATA}" \
    --block-device-mappings '[{"DeviceName":"/dev/sda1","Ebs":{"VolumeSize":30,"VolumeType":"gp3","DeleteOnTermination":true,"Encrypted":true}}]' \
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

# Get public IP
PUBLIC_IP=$(aws ec2 describe-instances \
    --instance-ids "${INSTANCE_ID}" \
    --query 'Reservations[0].Instances[0].PublicIpAddress' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}")

echo ""
echo "╔══════════════════════════════════════════════════════════════════════════════╗"
echo "║                         EC2 Provisioning Complete!                            ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""
echo "  Instance ID:   ${INSTANCE_ID}"
echo "  Public IP:     ${PUBLIC_IP}"
echo "  Instance Type: ${INSTANCE_TYPE}"
echo "  Region:        ${AWS_REGION}"
echo ""
echo "  SSH Command:   ssh -i ${PRIVATE_KEY_PATH} ubuntu@${PUBLIC_IP}"
echo ""
log_warn "Note: Installation takes 2-3 minutes after boot."
echo ""
echo "  Check health:  curl http://${PUBLIC_IP}:3000/health"
echo "  View logs:     ssh -i ${PRIVATE_KEY_PATH} ubuntu@${PUBLIC_IP} 'sudo journalctl -u claude-code-fastmcp -f'"
echo "  Install log:   ssh -i ${PRIVATE_KEY_PATH} ubuntu@${PUBLIC_IP} 'sudo cat /var/log/claude-code-mcp-install.log'"
echo ""
echo "  API Key:       ssh -i ${PRIVATE_KEY_PATH} ubuntu@${PUBLIC_IP} 'sudo cat /etc/claude-code-mcp/fastmcp.env | grep API_KEY'"
echo ""
log_info "=== Claude CLI Authentication ==="
echo "  After installation completes, SSH in and authenticate Claude:"
echo "    ssh -i ${PRIVATE_KEY_PATH} ubuntu@${PUBLIC_IP}"
echo "    sudo -u claude claude"
echo ""
log_info "To terminate this instance later, run:"
echo "  ./deployment/scripts/terminate-ec2.sh --profile ${AWS_PROFILE} --region ${AWS_REGION} --name ${INSTANCE_NAME}"
echo ""

log_info "Provisioning script completed successfully!"
