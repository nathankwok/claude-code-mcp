#!/bin/bash
# Claude Code MCP FastMCP Server - AWS CLI EC2 Termination Script
# Reason: Clean teardown of EC2 instance and associated resources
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
INSTANCE_NAME="${INSTANCE_NAME:-claude-code-mcp}"
INSTANCE_ID=""
KEY_NAME="${KEY_NAME:-claude-code-mcp-key}"
SKIP_SSO_LOGIN="${SKIP_SSO_LOGIN:-false}"
AUTO_APPROVE="${AUTO_APPROVE:-false}"
PRIVATE_KEY_PATH="${HOME}/.ssh/${KEY_NAME}.pem"

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Terminate EC2 instance and cleanup associated AWS resources"
    echo ""
    echo "Options:"
    echo "  -p, --profile PROFILE      AWS SSO profile name (default: default)"
    echo "  -r, --region REGION        AWS region (default: us-west-2)"
    echo "  -n, --name NAME            Instance name tag (default: claude-code-mcp)"
    echo "  -i, --instance-id ID       Instance ID (alternative to --name)"
    echo "  -k, --key-name NAME        SSH key pair name to delete (default: claude-code-mcp-key)"
    echo "  -s, --skip-sso             Skip AWS SSO login prompt"
    echo "  -a, --auto-approve         Skip confirmation prompts (DANGEROUS!)"
    echo "  -h, --help                 Show this help message"
    echo ""
    echo "Examples:"
    echo "  $0 --profile my-sso-profile --name claude-code-mcp"
    echo "  $0 --instance-id i-0123456789abcdef"
    echo "  $0 --auto-approve  # Skip confirmation (use with caution!)"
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
        -n|--name)
            INSTANCE_NAME="$2"
            shift 2
            ;;
        -i|--instance-id)
            INSTANCE_ID="$2"
            shift 2
            ;;
        -k|--key-name)
            KEY_NAME="$2"
            PRIVATE_KEY_PATH="${HOME}/.ssh/${KEY_NAME}.pem"
            shift 2
            ;;
        -s|--skip-sso)
            SKIP_SSO_LOGIN="true"
            shift
            ;;
        -a|--auto-approve)
            AUTO_APPROVE="true"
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
echo "║        Claude Code MCP FastMCP Server - AWS EC2 Termination                 ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""

log_warn "This will DESTROY AWS resources for Claude Code MCP!"
echo ""

# Check prerequisites
log_step "Checking prerequisites..."

if ! command -v aws &> /dev/null; then
    log_error "AWS CLI is not installed."
    exit 1
fi

# AWS SSO Login
log_step "Configuring AWS authentication..."
log_info "Using AWS profile: ${AWS_PROFILE}"
log_info "Target region: ${AWS_REGION}"

if [[ "${SKIP_SSO_LOGIN}" != "true" ]]; then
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
log_info "Authenticated to account: ${AWS_ACCOUNT_ID}"

# Find instance by name or use provided ID
log_step "Finding EC2 instance..."
if [[ -z "${INSTANCE_ID}" ]]; then
    INSTANCE_ID=$(aws ec2 describe-instances \
        --filters "Name=tag:Name,Values=${INSTANCE_NAME}" "Name=instance-state-name,Values=running,stopped,pending" \
        --query 'Reservations[0].Instances[0].InstanceId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "None")

    if [[ -z "${INSTANCE_ID}" ]] || [[ "${INSTANCE_ID}" == "None" ]]; then
        log_error "No instance found with name '${INSTANCE_NAME}'"
        log_info "Use --instance-id to specify an instance ID directly"
        exit 1
    fi
    log_info "Found instance by name: ${INSTANCE_ID}"
else
    # Verify instance exists
    VERIFY=$(aws ec2 describe-instances \
        --instance-ids "${INSTANCE_ID}" \
        --query 'Reservations[0].Instances[0].InstanceId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "None")

    if [[ "${VERIFY}" == "None" ]]; then
        log_error "Instance '${INSTANCE_ID}' not found"
        exit 1
    fi
    log_info "Using provided instance ID: ${INSTANCE_ID}"
fi

# Get instance details
PUBLIC_IP=$(aws ec2 describe-instances \
    --instance-ids "${INSTANCE_ID}" \
    --query 'Reservations[0].Instances[0].PublicIpAddress' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "N/A")

INSTANCE_STATE=$(aws ec2 describe-instances \
    --instance-ids "${INSTANCE_ID}" \
    --query 'Reservations[0].Instances[0].State.Name' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}")

# Find security group
SG_NAME="${INSTANCE_NAME}-sg"
SG_ID=$(aws ec2 describe-security-groups \
    --filters "Name=group-name,Values=${SG_NAME}" \
    --query 'SecurityGroups[0].GroupId' \
    --output text \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null || echo "None")

# Show resources to be deleted
echo ""
log_step "Resources to be deleted:"
echo ""
echo "  EC2 Instance:"
echo "    - ID:     ${INSTANCE_ID}"
echo "    - Name:   ${INSTANCE_NAME}"
echo "    - IP:     ${PUBLIC_IP}"
echo "    - State:  ${INSTANCE_STATE}"
echo ""
echo "  Security Group:"
if [[ "${SG_ID}" != "None" ]] && [[ -n "${SG_ID}" ]]; then
    echo "    - ID:     ${SG_ID}"
    echo "    - Name:   ${SG_NAME}"
else
    echo "    - (not found or already deleted)"
fi
echo ""
echo "  Key Pair:"
echo "    - Name:   ${KEY_NAME}"
echo ""

# Final confirmation
if [[ "${AUTO_APPROVE}" != "true" ]]; then
    echo ""
    log_warn "╔════════════════════════════════════════════════════════════════════════╗"
    log_warn "║                           FINAL WARNING                                 ║"
    log_warn "╠════════════════════════════════════════════════════════════════════════╣"
    log_warn "║  This will permanently delete:                                          ║"
    log_warn "║    - EC2 instance and all data                                          ║"
    log_warn "║    - Security group                                                     ║"
    log_warn "║    - AWS key pair (local file will remain)                              ║"
    log_warn "╚════════════════════════════════════════════════════════════════════════╝"
    echo ""
    read -p "Type 'yes' to confirm destruction: " CONFIRM

    if [[ "${CONFIRM}" != "yes" ]]; then
        log_info "Termination cancelled."
        exit 0
    fi
fi

# Terminate instance
log_step "Terminating EC2 instance..."
aws ec2 terminate-instances \
    --instance-ids "${INSTANCE_ID}" \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" > /dev/null

log_info "Termination initiated for ${INSTANCE_ID}"

# Wait for instance to terminate
log_step "Waiting for instance to terminate..."
aws ec2 wait instance-terminated \
    --instance-ids "${INSTANCE_ID}" \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}"

log_info "Instance terminated"

# Delete security group
if [[ "${SG_ID}" != "None" ]] && [[ -n "${SG_ID}" ]]; then
    log_step "Deleting security group..."
    # Reason: Wait a moment for ENI to be fully released
    sleep 5
    if aws ec2 delete-security-group \
        --group-id "${SG_ID}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null; then
        log_info "Security group deleted: ${SG_ID}"
    else
        log_warn "Could not delete security group (may have dependencies)"
    fi
fi

# Delete key pair from AWS
log_step "Deleting key pair from AWS..."
if aws ec2 delete-key-pair \
    --key-name "${KEY_NAME}" \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null; then
    log_info "Key pair deleted from AWS: ${KEY_NAME}"
else
    log_warn "Could not delete key pair (may not exist)"
fi

echo ""
echo "╔══════════════════════════════════════════════════════════════════════════════╗"
echo "║                         Termination Complete!                                ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""
log_info "All AWS resources have been terminated."
echo ""
log_info "Note: The SSH private key file still exists locally at:"
echo "  ${PRIVATE_KEY_PATH}"
echo ""
log_info "To remove it manually:"
echo "  rm ${PRIVATE_KEY_PATH} ${PRIVATE_KEY_PATH}.pub"
echo ""

log_info "Termination script completed successfully!"
