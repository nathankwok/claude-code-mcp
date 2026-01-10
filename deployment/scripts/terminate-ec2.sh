#!/bin/bash
# Claude Code MCP FastMCP Server - AWS CLI EC2 Termination Script
# Reason: Clean teardown of EC2 instance and ALL associated VPC infrastructure
# Returns AWS account to pre-provisioning state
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
INSTANCE_NAME="${INSTANCE_NAME:-code-mcp}"
INSTANCE_ID=""
KEY_NAME=""  # Will be set to ${INSTANCE_NAME}-key after argument parsing if not specified
SKIP_SSO_LOGIN="${SKIP_SSO_LOGIN:-false}"
AUTO_APPROVE="${AUTO_APPROVE:-false}"
KEEP_DATA="${KEEP_DATA:-false}"  # If true, preserve EBS data volume for reuse
PRIVATE_KEY_PATH=""  # Will be set after KEY_NAME is determined

# Resource IDs (will be loaded from state file or discovered)
VPC_ID=""
IGW_ID=""
SUBNET_ID=""
RT_ID=""
SG_ID=""
ALLOCATION_ID=""
DATA_VOLUME_ID=""

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Terminate EC2 instance and cleanup ALL associated AWS resources"
    echo ""
    echo "This will delete:"
    echo "  - EC2 instance"
    echo "  - Elastic IP"
    echo "  - EBS data volume (unless --keep-data is specified)"
    echo "  - Security group"
    echo "  - SSH key pair (from AWS)"
    echo "  - Route table"
    echo "  - Subnet"
    echo "  - Internet gateway"
    echo "  - VPC"
    echo "  - Provisioning state file"
    echo ""
    echo "Options:"
    echo "  -p, --profile PROFILE      AWS SSO profile name (default: default)"
    echo "  -r, --region REGION        AWS region (default: us-west-1)"
    echo "  -n, --name NAME            Instance name tag (default: code-mcp)"
    echo "  -i, --instance-id ID       Instance ID (alternative to --name)"
    echo "  -k, --key-name NAME        SSH key pair name to delete (default: <instance-name>-key)"
    echo "  -s, --skip-sso             Skip AWS SSO login prompt"
    echo "  -a, --auto-approve         Skip confirmation prompts (DANGEROUS!)"
    echo "  -d, --keep-data            Preserve EBS data volume for reuse with new instance"
    echo "  -h, --help                 Show this help message"
    echo ""
    echo "Examples:"
    echo "  $0 --profile my-sso-profile --name code-mcp"
    echo "  $0 --instance-id i-0123456789abcdef"
    echo "  $0 --auto-approve  # Skip confirmation (use with caution!)"
    echo "  $0 --keep-data     # Preserve EBS data volume for reattachment"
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
        -d|--keep-data)
            KEEP_DATA="true"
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
VPC_NAME="${INSTANCE_NAME}-vpc"
IGW_NAME="${INSTANCE_NAME}-igw"
SUBNET_NAME="${INSTANCE_NAME}-subnet"
RT_NAME="${INSTANCE_NAME}-rt"
SG_NAME="${INSTANCE_NAME}-sg"
EIP_NAME="${INSTANCE_NAME}-eip"
DATA_VOLUME_NAME="${INSTANCE_NAME}-data"

echo ""
echo "╔══════════════════════════════════════════════════════════════════════════════╗"
echo "║        Claude Code MCP FastMCP Server - AWS EC2 Termination                 ║"
echo "║                     (Complete Infrastructure Teardown)                       ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""

log_warn "This will DESTROY ALL AWS resources for Claude Code MCP!"
echo ""

# Check prerequisites
log_step "Checking prerequisites..."

if ! command -v aws &> /dev/null; then
    log_error "AWS CLI is not installed."
    exit 1
fi

# =============================================================================
# LOAD STATE FILE (if exists)
# =============================================================================
STATE_FILE="$(dirname "$0")/../provision-state.json"
if [[ -f "${STATE_FILE}" ]]; then
    log_info "Found state file: ${STATE_FILE}"
    # Parse JSON using grep (no jq dependency)
    # Reason: Avoid requiring jq installation on all systems
    STATE_VPC_ID=$(grep -o '"vpc_id": "[^"]*"' "${STATE_FILE}" | cut -d'"' -f4 || echo "")
    STATE_IGW_ID=$(grep -o '"igw_id": "[^"]*"' "${STATE_FILE}" | cut -d'"' -f4 || echo "")
    STATE_SUBNET_ID=$(grep -o '"subnet_id": "[^"]*"' "${STATE_FILE}" | cut -d'"' -f4 || echo "")
    STATE_RT_ID=$(grep -o '"route_table_id": "[^"]*"' "${STATE_FILE}" | cut -d'"' -f4 || echo "")
    STATE_SG_ID=$(grep -o '"security_group_id": "[^"]*"' "${STATE_FILE}" | cut -d'"' -f4 || echo "")
    STATE_ALLOCATION_ID=$(grep -o '"elastic_ip_allocation_id": "[^"]*"' "${STATE_FILE}" | cut -d'"' -f4 || echo "")
    STATE_INSTANCE_ID=$(grep -o '"instance_id": "[^"]*"' "${STATE_FILE}" | cut -d'"' -f4 || echo "")
    STATE_DATA_VOLUME_ID=$(grep -o '"data_volume_id": "[^"]*"' "${STATE_FILE}" | cut -d'"' -f4 || echo "")
    STATE_PRIVATE_KEY_PATH=$(grep -o '"private_key_path": "[^"]*"' "${STATE_FILE}" | cut -d'"' -f4 || echo "")

    # Use state file values if not already set
    [[ -z "${INSTANCE_ID}" ]] && INSTANCE_ID="${STATE_INSTANCE_ID}"
    [[ -n "${STATE_PRIVATE_KEY_PATH}" ]] && PRIVATE_KEY_PATH="${STATE_PRIVATE_KEY_PATH}"

    log_info "Loaded resource IDs from state file"
else
    log_warn "No state file found at ${STATE_FILE}"
    log_info "Will discover resources by name tags"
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

# =============================================================================
# DISCOVER RESOURCES (by name if not in state file)
# =============================================================================
log_step "Discovering resources..."

# Find instance by name or use provided ID
if [[ -z "${INSTANCE_ID}" ]] || [[ "${INSTANCE_ID}" == "null" ]]; then
    INSTANCE_ID=$(aws ec2 describe-instances \
        --filters "Name=tag:Name,Values=${INSTANCE_NAME}" "Name=instance-state-name,Values=running,stopped,pending" \
        --query 'Reservations[0].Instances[0].InstanceId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "None")
fi

# Discover VPC
if [[ -z "${VPC_ID}" ]] || [[ "${VPC_ID}" == "null" ]]; then
    VPC_ID=$(aws ec2 describe-vpcs \
        --filters "Name=tag:Name,Values=${VPC_NAME}" \
        --query 'Vpcs[0].VpcId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "None")
    [[ -z "${VPC_ID}" ]] && VPC_ID="${STATE_VPC_ID}"
fi

# Discover Internet Gateway
if [[ -z "${IGW_ID}" ]] || [[ "${IGW_ID}" == "null" ]]; then
    IGW_ID=$(aws ec2 describe-internet-gateways \
        --filters "Name=tag:Name,Values=${IGW_NAME}" \
        --query 'InternetGateways[0].InternetGatewayId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "None")
    [[ -z "${IGW_ID}" ]] && IGW_ID="${STATE_IGW_ID}"
fi

# Discover Subnet
if [[ -z "${SUBNET_ID}" ]] || [[ "${SUBNET_ID}" == "null" ]]; then
    SUBNET_ID=$(aws ec2 describe-subnets \
        --filters "Name=tag:Name,Values=${SUBNET_NAME}" \
        --query 'Subnets[0].SubnetId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "None")
    [[ -z "${SUBNET_ID}" ]] && SUBNET_ID="${STATE_SUBNET_ID}"
fi

# Discover Route Table
if [[ -z "${RT_ID}" ]] || [[ "${RT_ID}" == "null" ]]; then
    RT_ID=$(aws ec2 describe-route-tables \
        --filters "Name=tag:Name,Values=${RT_NAME}" \
        --query 'RouteTables[0].RouteTableId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "None")
    [[ -z "${RT_ID}" ]] && RT_ID="${STATE_RT_ID}"
fi

# Discover Security Group
if [[ -z "${SG_ID}" ]] || [[ "${SG_ID}" == "null" ]]; then
    # Need VPC ID to find security group
    LOOKUP_VPC="${VPC_ID}"
    [[ -z "${LOOKUP_VPC}" || "${LOOKUP_VPC}" == "None" ]] && LOOKUP_VPC="${STATE_VPC_ID}"

    if [[ -n "${LOOKUP_VPC}" ]] && [[ "${LOOKUP_VPC}" != "None" ]]; then
        SG_ID=$(aws ec2 describe-security-groups \
            --filters "Name=group-name,Values=${SG_NAME}" "Name=vpc-id,Values=${LOOKUP_VPC}" \
            --query 'SecurityGroups[0].GroupId' \
            --output text \
            --profile "${AWS_PROFILE}" \
            --region "${AWS_REGION}" 2>/dev/null || echo "None")
    fi
    [[ -z "${SG_ID}" ]] && SG_ID="${STATE_SG_ID}"
fi

# Discover Elastic IP
if [[ -z "${ALLOCATION_ID}" ]] || [[ "${ALLOCATION_ID}" == "null" ]]; then
    ALLOCATION_ID=$(aws ec2 describe-addresses \
        --filters "Name=tag:Name,Values=${EIP_NAME}" \
        --query 'Addresses[0].AllocationId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "None")
    [[ -z "${ALLOCATION_ID}" ]] && ALLOCATION_ID="${STATE_ALLOCATION_ID}"
fi

# Discover Data Volume
if [[ -z "${DATA_VOLUME_ID}" ]] || [[ "${DATA_VOLUME_ID}" == "null" ]]; then
    DATA_VOLUME_ID=$(aws ec2 describe-volumes \
        --filters "Name=tag:Name,Values=${DATA_VOLUME_NAME}" \
        --query 'Volumes[0].VolumeId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "None")
    [[ -z "${DATA_VOLUME_ID}" ]] && DATA_VOLUME_ID="${STATE_DATA_VOLUME_ID}"
fi

# Get instance details if found
PUBLIC_IP="N/A"
INSTANCE_STATE="N/A"
if [[ -n "${INSTANCE_ID}" ]] && [[ "${INSTANCE_ID}" != "None" ]]; then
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
        --region "${AWS_REGION}" 2>/dev/null || echo "N/A")
fi

# Get Elastic IP address
EIP_ADDRESS="N/A"
if [[ -n "${ALLOCATION_ID}" ]] && [[ "${ALLOCATION_ID}" != "None" ]]; then
    EIP_ADDRESS=$(aws ec2 describe-addresses \
        --allocation-ids "${ALLOCATION_ID}" \
        --query 'Addresses[0].PublicIp' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "N/A")
fi

# =============================================================================
# SHOW RESOURCES TO BE DELETED
# =============================================================================
echo ""
log_step "Resources to be deleted:"
echo ""
echo "  EC2 Instance:"
if [[ -n "${INSTANCE_ID}" ]] && [[ "${INSTANCE_ID}" != "None" ]]; then
    echo "    - ID:     ${INSTANCE_ID}"
    echo "    - Name:   ${INSTANCE_NAME}"
    echo "    - IP:     ${PUBLIC_IP}"
    echo "    - State:  ${INSTANCE_STATE}"
else
    echo "    - (not found)"
fi
echo ""
echo "  Elastic IP:"
if [[ -n "${ALLOCATION_ID}" ]] && [[ "${ALLOCATION_ID}" != "None" ]]; then
    echo "    - ID:     ${ALLOCATION_ID}"
    echo "    - IP:     ${EIP_ADDRESS}"
else
    echo "    - (not found)"
fi
echo ""
echo "  Data Volume:"
if [[ -n "${DATA_VOLUME_ID}" ]] && [[ "${DATA_VOLUME_ID}" != "None" ]]; then
    echo "    - ID:     ${DATA_VOLUME_ID}"
    if [[ "${KEEP_DATA}" == "true" ]]; then
        echo "    - Status: WILL BE PRESERVED (--keep-data specified)"
    else
        echo "    - Status: WILL BE DELETED"
    fi
else
    echo "    - (not found or will be auto-deleted with instance)"
fi
echo ""
echo "  Security Group:"
if [[ -n "${SG_ID}" ]] && [[ "${SG_ID}" != "None" ]]; then
    echo "    - ID:     ${SG_ID}"
    echo "    - Name:   ${SG_NAME}"
else
    echo "    - (not found)"
fi
echo ""
echo "  Key Pair:"
echo "    - Name:   ${KEY_NAME}"
echo ""
echo "  Route Table:"
if [[ -n "${RT_ID}" ]] && [[ "${RT_ID}" != "None" ]]; then
    echo "    - ID:     ${RT_ID}"
else
    echo "    - (not found)"
fi
echo ""
echo "  Subnet:"
if [[ -n "${SUBNET_ID}" ]] && [[ "${SUBNET_ID}" != "None" ]]; then
    echo "    - ID:     ${SUBNET_ID}"
else
    echo "    - (not found)"
fi
echo ""
echo "  Internet Gateway:"
if [[ -n "${IGW_ID}" ]] && [[ "${IGW_ID}" != "None" ]]; then
    echo "    - ID:     ${IGW_ID}"
else
    echo "    - (not found)"
fi
echo ""
echo "  VPC:"
if [[ -n "${VPC_ID}" ]] && [[ "${VPC_ID}" != "None" ]]; then
    echo "    - ID:     ${VPC_ID}"
else
    echo "    - (not found)"
fi
echo ""

# Final confirmation
if [[ "${AUTO_APPROVE}" != "true" ]]; then
    echo ""
    log_warn "╔════════════════════════════════════════════════════════════════════════╗"
    log_warn "║                           FINAL WARNING                                 ║"
    log_warn "╠════════════════════════════════════════════════════════════════════════╣"
    log_warn "║  This will permanently delete:                                          ║"
    log_warn "║    - EC2 instance and all data                                          ║"
    log_warn "║    - Elastic IP (static IP will be released)                            ║"
    if [[ "${KEEP_DATA}" == "true" ]]; then
    log_warn "║    - EBS data volume: PRESERVED (--keep-data)                           ║"
    else
    log_warn "║    - EBS data volume (workspace data will be lost!)                     ║"
    fi
    log_warn "║    - Security group                                                     ║"
    log_warn "║    - Route table and subnet                                             ║"
    log_warn "║    - Internet gateway                                                   ║"
    log_warn "║    - VPC                                                                ║"
    log_warn "║    - AWS key pair (local file will remain)                              ║"
    log_warn "╚════════════════════════════════════════════════════════════════════════╝"
    echo ""
    read -p "Type 'yes' to confirm destruction: " CONFIRM

    if [[ "${CONFIRM}" != "yes" ]]; then
        log_info "Termination cancelled."
        exit 0
    fi
fi

# =============================================================================
# 1. RELEASE ELASTIC IP
# =============================================================================
if [[ -n "${ALLOCATION_ID}" ]] && [[ "${ALLOCATION_ID}" != "None" ]]; then
    log_step "Releasing Elastic IP..."

    # Disassociate first (if associated)
    ASSOC_ID=$(aws ec2 describe-addresses \
        --allocation-ids "${ALLOCATION_ID}" \
        --query 'Addresses[0].AssociationId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "None")

    if [[ -n "${ASSOC_ID}" ]] && [[ "${ASSOC_ID}" != "None" ]]; then
        log_info "Disassociating Elastic IP..."
        aws ec2 disassociate-address \
            --association-id "${ASSOC_ID}" \
            --profile "${AWS_PROFILE}" \
            --region "${AWS_REGION}" 2>/dev/null || true
    fi

    # Release the Elastic IP
    aws ec2 release-address \
        --allocation-id "${ALLOCATION_ID}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || true
    log_info "Elastic IP released: ${EIP_ADDRESS}"
fi

# =============================================================================
# 2. TERMINATE EC2 INSTANCE
# =============================================================================
if [[ -n "${INSTANCE_ID}" ]] && [[ "${INSTANCE_ID}" != "None" ]]; then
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
else
    log_warn "No instance to terminate"
fi

# =============================================================================
# 3. DELETE DATA VOLUME (if exists and not auto-deleted, unless --keep-data)
# =============================================================================
if [[ -n "${DATA_VOLUME_ID}" ]] && [[ "${DATA_VOLUME_ID}" != "None" ]]; then
    # Reason: With DeleteOnTermination=false, volume persists after instance termination
    # Wait a moment for volume to be detached from terminated instance
    sleep 5

    if [[ "${KEEP_DATA}" == "true" ]]; then
        # Preserve data volume for reattachment to new instance
        log_step "Preserving data volume (--keep-data specified)..."
        log_info "Data volume preserved: ${DATA_VOLUME_ID}"
        log_info "Volume can be reattached to new instance by running provision-ec2.sh"
        log_info "Volume Name tag: ${DATA_VOLUME_NAME}"
    else
        log_step "Checking data volume status..."

        VOLUME_STATE=$(aws ec2 describe-volumes \
            --volume-ids "${DATA_VOLUME_ID}" \
            --query 'Volumes[0].State' \
            --output text \
            --profile "${AWS_PROFILE}" \
            --region "${AWS_REGION}" 2>/dev/null || echo "deleted")

        if [[ "${VOLUME_STATE}" != "deleted" ]] && [[ "${VOLUME_STATE}" != "deleting" ]]; then
            log_step "Deleting data volume..."
            aws ec2 delete-volume \
                --volume-id "${DATA_VOLUME_ID}" \
                --profile "${AWS_PROFILE}" \
                --region "${AWS_REGION}" 2>/dev/null || true
            log_info "Data volume deleted: ${DATA_VOLUME_ID}"
        else
            log_info "Data volume already deleted (DeleteOnTermination)"
        fi
    fi
fi

# =============================================================================
# 4. DELETE SECURITY GROUP
# =============================================================================
if [[ -n "${SG_ID}" ]] && [[ "${SG_ID}" != "None" ]]; then
    log_step "Deleting security group..."
    # Reason: Wait for ENI to be fully released after instance termination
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

# =============================================================================
# 5. DELETE KEY PAIR FROM AWS
# =============================================================================
log_step "Deleting key pair from AWS..."
if aws ec2 delete-key-pair \
    --key-name "${KEY_NAME}" \
    --profile "${AWS_PROFILE}" \
    --region "${AWS_REGION}" 2>/dev/null; then
    log_info "Key pair deleted from AWS: ${KEY_NAME}"
else
    log_warn "Could not delete key pair (may not exist)"
fi

# =============================================================================
# 6. DELETE ROUTE TABLE
# =============================================================================
if [[ -n "${RT_ID}" ]] && [[ "${RT_ID}" != "None" ]]; then
    log_step "Deleting route table..."

    # Get all non-main associations and disassociate them
    ASSOC_IDS=$(aws ec2 describe-route-tables \
        --route-table-ids "${RT_ID}" \
        --query 'RouteTables[0].Associations[?!Main].RouteTableAssociationId' \
        --output text \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null || echo "")

    for ASSOC_ID in ${ASSOC_IDS}; do
        if [[ -n "${ASSOC_ID}" ]] && [[ "${ASSOC_ID}" != "None" ]]; then
            log_info "Disassociating route table..."
            aws ec2 disassociate-route-table \
                --association-id "${ASSOC_ID}" \
                --profile "${AWS_PROFILE}" \
                --region "${AWS_REGION}" 2>/dev/null || true
        fi
    done

    # Delete the route table
    if aws ec2 delete-route-table \
        --route-table-id "${RT_ID}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null; then
        log_info "Route table deleted: ${RT_ID}"
    else
        log_warn "Could not delete route table (may be main route table)"
    fi
fi

# =============================================================================
# 7. DELETE SUBNET
# =============================================================================
if [[ -n "${SUBNET_ID}" ]] && [[ "${SUBNET_ID}" != "None" ]]; then
    log_step "Deleting subnet..."
    if aws ec2 delete-subnet \
        --subnet-id "${SUBNET_ID}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null; then
        log_info "Subnet deleted: ${SUBNET_ID}"
    else
        log_warn "Could not delete subnet (may have dependencies)"
    fi
fi

# =============================================================================
# 8. DETACH AND DELETE INTERNET GATEWAY
# =============================================================================
if [[ -n "${IGW_ID}" ]] && [[ "${IGW_ID}" != "None" ]]; then
    log_step "Deleting internet gateway..."

    # Detach from VPC first
    if [[ -n "${VPC_ID}" ]] && [[ "${VPC_ID}" != "None" ]]; then
        log_info "Detaching internet gateway from VPC..."
        aws ec2 detach-internet-gateway \
            --internet-gateway-id "${IGW_ID}" \
            --vpc-id "${VPC_ID}" \
            --profile "${AWS_PROFILE}" \
            --region "${AWS_REGION}" 2>/dev/null || true
    fi

    # Delete the internet gateway
    if aws ec2 delete-internet-gateway \
        --internet-gateway-id "${IGW_ID}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null; then
        log_info "Internet gateway deleted: ${IGW_ID}"
    else
        log_warn "Could not delete internet gateway"
    fi
fi

# =============================================================================
# 9. DELETE VPC
# =============================================================================
if [[ -n "${VPC_ID}" ]] && [[ "${VPC_ID}" != "None" ]]; then
    log_step "Deleting VPC..."
    if aws ec2 delete-vpc \
        --vpc-id "${VPC_ID}" \
        --profile "${AWS_PROFILE}" \
        --region "${AWS_REGION}" 2>/dev/null; then
        log_info "VPC deleted: ${VPC_ID}"
    else
        log_warn "Could not delete VPC (may have remaining dependencies)"
    fi
fi

# =============================================================================
# 10. DELETE STATE FILE
# =============================================================================
if [[ -f "${STATE_FILE}" ]]; then
    log_step "Deleting state file..."
    rm -f "${STATE_FILE}"
    log_info "State file deleted: ${STATE_FILE}"
fi

# =============================================================================
# 11. PROMPT TO DELETE LOCAL SSH KEY
# =============================================================================
echo ""
echo "╔══════════════════════════════════════════════════════════════════════════════╗"
echo "║                         Termination Complete!                                ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""
log_info "All AWS resources have been terminated."
echo ""

# Show preserved resources if --keep-data was used
if [[ "${KEEP_DATA}" == "true" ]] && [[ -n "${DATA_VOLUME_ID}" ]] && [[ "${DATA_VOLUME_ID}" != "None" ]]; then
    echo ""
    log_info "╔════════════════════════════════════════════════════════════════════════╗"
    log_info "║                    PRESERVED RESOURCES                                  ║"
    log_info "╚════════════════════════════════════════════════════════════════════════╝"
    echo ""
    log_info "EBS Data Volume: ${DATA_VOLUME_ID}"
    log_info "Volume Name:     ${DATA_VOLUME_NAME}"
    echo ""
    log_info "To reattach this volume to a new instance:"
    echo "  1. Run provision-ec2.sh - it will find and reattach by Name tag"
    echo "  2. Your /workspace data will be available on the new instance"
    echo ""
fi

if [[ -f "${PRIVATE_KEY_PATH}" ]]; then
    echo ""
    log_info "Local SSH key still exists at: ${PRIVATE_KEY_PATH}"
    echo ""
    if [[ "${AUTO_APPROVE}" != "true" ]]; then
        read -p "Delete local SSH key? [y/N] " -n 1 -r
        echo ""
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            rm -f "${PRIVATE_KEY_PATH}" "${PRIVATE_KEY_PATH}.pub"
            log_info "Local SSH key deleted"
        else
            log_info "Local SSH key kept at ${PRIVATE_KEY_PATH}"
            echo ""
            log_info "To remove it manually:"
            echo "  rm ${PRIVATE_KEY_PATH} ${PRIVATE_KEY_PATH}.pub"
        fi
    else
        log_info "Auto-approve mode: keeping local SSH key"
        log_info "To remove it manually:"
        echo "  rm ${PRIVATE_KEY_PATH} ${PRIVATE_KEY_PATH}.pub"
    fi
fi

echo ""
log_info "Termination script completed successfully!"
