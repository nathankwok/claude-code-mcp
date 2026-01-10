#!/bin/bash
# Claude Code MCP FastMCP Server - Remote Update Script
# Reason: Trigger update on EC2 instance from local machine via SSH
# Usage: ./update-remote.sh [--profile PROFILE] [--region REGION] [--name NAME]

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

# Default configuration
AWS_PROFILE="${AWS_PROFILE:-default}"
AWS_REGION="${AWS_REGION:-us-west-1}"
INSTANCE_NAME="${INSTANCE_NAME:-code-mcp}"
FORCE_UPDATE=false

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Trigger update on EC2 instance from local machine via SSH"
    echo ""
    echo "Options:"
    echo "  -p, --profile PROFILE    AWS SSO profile name (default: default)"
    echo "  -r, --region REGION      AWS region (default: us-west-1)"
    echo "  -n, --name NAME          Instance name tag (default: code-mcp)"
    echo "  -f, --force              Force update even if already at latest commit"
    echo "  -h, --help               Show this help message"
    echo ""
    echo "The script will look for connection info in provision-state.json first,"
    echo "then fall back to AWS CLI to find the instance."
    echo ""
}

# Parse arguments
while [[ "$#" -gt 0 ]]; do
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
        -f|--force)
            FORCE_UPDATE=true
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
echo "║        Claude Code MCP FastMCP Server - Remote Update                        ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""

# Find instance connection info
log_step "Finding instance..."

# Check provision-state.json first
# Reason: Faster than AWS CLI call and doesn't require AWS auth
STATE_FILE="$(dirname "$0")/../provision-state.json"
if [[ -f "$STATE_FILE" ]]; then
    log_info "Found state file: $STATE_FILE"
    PUBLIC_IP=$(grep -o '"public_ip": "[^"]*"' "$STATE_FILE" | cut -d'"' -f4 || echo "")
    PRIVATE_KEY_PATH=$(grep -o '"private_key_path": "[^"]*"' "$STATE_FILE" | cut -d'"' -f4 || echo "")

    if [[ -n "$PUBLIC_IP" ]] && [[ "$PUBLIC_IP" != "None" ]]; then
        log_info "Using connection info from state file"
    else
        PUBLIC_IP=""
    fi
fi

# Fall back to AWS CLI if state file didn't have the info
if [[ -z "$PUBLIC_IP" ]]; then
    log_info "Looking up instance via AWS CLI..."

    # Check if AWS CLI is available
    if ! command -v aws &> /dev/null; then
        log_error "AWS CLI is not installed and no state file found"
        exit 1
    fi

    PUBLIC_IP=$(aws ec2 describe-instances \
        --filters "Name=tag:Name,Values=${INSTANCE_NAME}" "Name=instance-state-name,Values=running" \
        --query 'Reservations[0].Instances[0].PublicIpAddress' \
        --output text \
        --profile "$AWS_PROFILE" \
        --region "$AWS_REGION" 2>/dev/null || echo "None")

    PRIVATE_KEY_PATH="${HOME}/.ssh/${INSTANCE_NAME}-key.pem"
fi

# Validate connection info
if [[ -z "$PUBLIC_IP" ]] || [[ "$PUBLIC_IP" == "None" ]]; then
    log_error "Could not find running instance"
    echo ""
    echo "Make sure:"
    echo "  1. The instance is running"
    echo "  2. The instance has the correct Name tag: $INSTANCE_NAME"
    echo "  3. You're using the correct AWS profile and region"
    echo ""
    echo "Or check if provision-state.json exists at: $STATE_FILE"
    exit 1
fi

if [[ -z "$PRIVATE_KEY_PATH" ]] || [[ ! -f "$PRIVATE_KEY_PATH" ]]; then
    log_error "SSH private key not found at: $PRIVATE_KEY_PATH"
    echo ""
    echo "Make sure the SSH key exists or specify the correct instance name"
    exit 1
fi

log_info "Instance IP: $PUBLIC_IP"
log_info "SSH Key: $PRIVATE_KEY_PATH"

# Build update command
UPDATE_CMD="sudo /opt/claude-code-mcp/deployment/scripts/update-server.sh"
if [[ "$FORCE_UPDATE" == "true" ]]; then
    UPDATE_CMD="$UPDATE_CMD --force"
fi

# Connect and run update
log_step "Connecting to instance and running update..."
echo ""

# SSH and run update
# Reason: Use -t to allocate TTY for colored output, -o for non-interactive mode
ssh -t -i "$PRIVATE_KEY_PATH" \
    -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null \
    -o LogLevel=ERROR \
    "ubuntu@$PUBLIC_IP" \
    "$UPDATE_CMD"

UPDATE_EXIT_CODE=$?

echo ""

if [[ $UPDATE_EXIT_CODE -eq 0 ]]; then
    log_info "Verifying health from remote..."

    # Health check from local machine
    HEALTH_RESPONSE=$(curl -sf "http://$PUBLIC_IP:3000/health" 2>/dev/null || echo "FAILED")

    if [[ "$HEALTH_RESPONSE" != "FAILED" ]]; then
        log_info "Remote health check: OK"
        echo ""
        echo "Update complete! Service is running at:"
        echo "  Health: http://$PUBLIC_IP:3000/health"
        echo "  MCP:    http://$PUBLIC_IP:3000/mcp"
        echo ""
    else
        log_warn "Remote health check failed - service may still be starting"
        echo "Check manually: curl http://$PUBLIC_IP:3000/health"
    fi
elif [[ $UPDATE_EXIT_CODE -eq 1 ]]; then
    log_warn "Update failed but was rolled back to previous version"
    echo "Check the update log on the server for details"
elif [[ $UPDATE_EXIT_CODE -eq 2 ]]; then
    log_error "Update and rollback both failed!"
    echo "Manual intervention required on the server"
else
    log_error "SSH connection failed or script encountered an error"
fi

exit $UPDATE_EXIT_CODE
