#!/bin/bash
# Claude Code MCP FastMCP Server - Destroy Script
# Reason: Wrapper script to tear down all AWS infrastructure created by Terraform
set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Script directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TERRAFORM_DIR="${SCRIPT_DIR}/../terraform"

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }
log_step() { echo -e "${BLUE}[STEP]${NC} $1"; }

# Default values
AWS_PROFILE="${AWS_PROFILE:-default}"
SKIP_SSO_LOGIN="${SKIP_SSO_LOGIN:-false}"

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Destroy Claude Code MCP FastMCP server AWS infrastructure"
    echo ""
    echo "Options:"
    echo "  -p, --profile PROFILE    AWS SSO profile name (default: default)"
    echo "  -s, --skip-sso           Skip AWS SSO login prompt"
    echo "  -a, --auto-approve       Auto-approve Terraform destroy (DANGEROUS!)"
    echo "  -h, --help               Show this help message"
    echo ""
    echo "Environment Variables:"
    echo "  AWS_PROFILE              AWS SSO profile name"
    echo ""
    echo "Examples:"
    echo "  $0 --profile my-sso-profile"
    echo "  $0 --auto-approve  # Skip confirmation (use with caution!)"
    echo ""
}

# Parse command line arguments
AUTO_APPROVE=""
while [[ $# -gt 0 ]]; do
    case $1 in
        -p|--profile)
            AWS_PROFILE="$2"
            shift 2
            ;;
        -s|--skip-sso)
            SKIP_SSO_LOGIN="true"
            shift
            ;;
        -a|--auto-approve)
            AUTO_APPROVE="-auto-approve"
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
echo "║         Claude Code MCP FastMCP Server - AWS Infrastructure Destroy          ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""

log_warn "This will DESTROY all AWS resources created for Claude Code MCP!"
echo ""

# Check if Terraform state exists
if [[ ! -f "${TERRAFORM_DIR}/terraform.tfstate" ]] && [[ ! -d "${TERRAFORM_DIR}/.terraform" ]]; then
    log_error "No Terraform state found. Nothing to destroy."
    log_info "Have you run deploy.sh first?"
    exit 1
fi

# Check prerequisites
log_step "Checking prerequisites..."

if ! command -v terraform &> /dev/null; then
    log_error "Terraform is not installed."
    exit 1
fi

if ! command -v aws &> /dev/null; then
    log_error "AWS CLI is not installed."
    exit 1
fi

# AWS SSO Login
log_step "Configuring AWS authentication..."
log_info "Using AWS profile: ${AWS_PROFILE}"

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
if ! aws sts get-caller-identity --profile "${AWS_PROFILE}" &> /dev/null; then
    log_error "AWS credentials are not valid. Please run: aws sso login --profile ${AWS_PROFILE}"
    exit 1
fi

AWS_ACCOUNT_ID=$(aws sts get-caller-identity --profile "${AWS_PROFILE}" --query 'Account' --output text)
log_info "Authenticated to account: ${AWS_ACCOUNT_ID}"

# Change to Terraform directory
cd "${TERRAFORM_DIR}"

# Show current resources
log_step "Current resources to be destroyed:"
echo ""
terraform state list 2>/dev/null || log_warn "Unable to list state - may be empty or corrupted"
echo ""

# Final confirmation
if [[ -z "${AUTO_APPROVE}" ]]; then
    echo ""
    log_warn "╔════════════════════════════════════════════════════════════════════════╗"
    log_warn "║                           FINAL WARNING                                 ║"
    log_warn "╠════════════════════════════════════════════════════════════════════════╣"
    log_warn "║  This will permanently delete:                                          ║"
    log_warn "║    - EC2 instance and all data                                          ║"
    log_warn "║    - VPC, subnet, internet gateway                                      ║"
    log_warn "║    - Security group                                                     ║"
    log_warn "║    - SSH key pair (local file will remain)                              ║"
    log_warn "╚════════════════════════════════════════════════════════════════════════╝"
    echo ""
    read -p "Type 'yes' to confirm destruction: " CONFIRM

    if [[ "${CONFIRM}" != "yes" ]]; then
        log_info "Destruction cancelled."
        exit 0
    fi
fi

# Destroy
log_step "Destroying Terraform resources..."
terraform destroy ${AUTO_APPROVE}

echo ""
echo "╔══════════════════════════════════════════════════════════════════════════════╗"
echo "║                      Infrastructure Destroyed!                               ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""

log_info "All AWS resources have been destroyed."
echo ""
log_info "Note: The SSH private key file still exists locally at:"
echo "  ~/.ssh/claude-code-mcp-key.pem"
echo ""
log_info "To remove it manually:"
echo "  rm ~/.ssh/claude-code-mcp-key.pem"
echo ""
log_info "To remove Terraform state and config:"
echo "  rm -rf ${TERRAFORM_DIR}/.terraform"
echo "  rm -f ${TERRAFORM_DIR}/terraform.tfstate*"
echo "  rm -f ${TERRAFORM_DIR}/terraform.tfvars"
echo ""

log_info "Destroy script completed successfully!"
