#!/bin/bash
# Claude Code MCP FastMCP Server - Deployment Script
# Reason: Wrapper script for Terraform deployment with AWS SSO authentication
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
AWS_REGION="${AWS_REGION:-us-west-1}"
SKIP_SSO_LOGIN="${SKIP_SSO_LOGIN:-false}"

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Deploy Claude Code MCP FastMCP server to AWS EC2"
    echo ""
    echo "Options:"
    echo "  -p, --profile PROFILE    AWS SSO profile name (default: default)"
    echo "  -r, --region REGION      AWS region (default: us-west-1)"
    echo "  -s, --skip-sso           Skip AWS SSO login prompt"
    echo "  -a, --auto-approve       Auto-approve Terraform apply"
    echo "  -h, --help               Show this help message"
    echo ""
    echo "Environment Variables:"
    echo "  AWS_PROFILE              AWS SSO profile name"
    echo "  AWS_REGION               AWS region"
    echo "  TF_VAR_api_key           Pre-set API key (optional)"
    echo ""
    echo "Examples:"
    echo "  $0 --profile my-sso-profile --region us-east-1"
    echo "  AWS_PROFILE=prod $0 --auto-approve"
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
        -r|--region)
            AWS_REGION="$2"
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
echo "║           Claude Code MCP FastMCP Server - AWS Deployment                    ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""

# Check prerequisites
log_step "Checking prerequisites..."

if ! command -v terraform &> /dev/null; then
    log_error "Terraform is not installed. Please install Terraform >= 1.5.0"
    echo "  Install: https://developer.hashicorp.com/terraform/install"
    exit 1
fi

TERRAFORM_VERSION=$(terraform version -json | jq -r '.terraform_version' 2>/dev/null || terraform version | head -n1 | cut -d'v' -f2)
log_info "Terraform version: ${TERRAFORM_VERSION}"

if ! command -v aws &> /dev/null; then
    log_error "AWS CLI is not installed. Please install AWS CLI v2"
    echo "  Install: https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
    exit 1
fi

log_info "AWS CLI version: $(aws --version | cut -d' ' -f1)"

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
if ! aws sts get-caller-identity --profile "${AWS_PROFILE}" &> /dev/null; then
    log_error "AWS credentials are not valid. Please run: aws sso login --profile ${AWS_PROFILE}"
    exit 1
fi

AWS_ACCOUNT_ID=$(aws sts get-caller-identity --profile "${AWS_PROFILE}" --query 'Account' --output text)
AWS_USER=$(aws sts get-caller-identity --profile "${AWS_PROFILE}" --query 'Arn' --output text | rev | cut -d'/' -f1 | rev)
log_info "Authenticated as: ${AWS_USER} in account ${AWS_ACCOUNT_ID}"

# Change to Terraform directory
cd "${TERRAFORM_DIR}"

# Initialize Terraform
log_step "Initializing Terraform..."
terraform init -upgrade

# Create terraform.tfvars if it doesn't exist
if [[ ! -f terraform.tfvars ]]; then
    log_info "Creating terraform.tfvars with default values..."
    cat > terraform.tfvars << EOF
# Claude Code MCP FastMCP Server - Terraform Variables
# Modify these values as needed

aws_region  = "${AWS_REGION}"
aws_profile = "${AWS_PROFILE}"

# Instance configuration
instance_type    = "t3.medium"
root_volume_size = 15

# SSH key
key_name         = "claude-code-mcp-key"
private_key_path = "~/.ssh/claude-code-mcp-key.pem"

# Leave empty to auto-generate API key
# api_key = ""
EOF
    log_info "Created terraform.tfvars - review and modify if needed"
fi

# Plan
log_step "Planning Terraform deployment..."
terraform plan -out=tfplan

echo ""
log_warn "Review the plan above before proceeding."
echo ""

# Apply
log_step "Applying Terraform configuration..."
if [[ -n "${AUTO_APPROVE}" ]]; then
    terraform apply ${AUTO_APPROVE} tfplan
else
    terraform apply tfplan
fi

# Show outputs
echo ""
echo "╔══════════════════════════════════════════════════════════════════════════════╗"
echo "║                         Deployment Complete!                                  ║"
echo "╚══════════════════════════════════════════════════════════════════════════════╝"
echo ""

terraform output deployment_summary

echo ""
log_info "To get the API key (sensitive):"
echo "  terraform output -raw api_key"
echo ""
log_info "To get Claude Desktop config:"
echo "  terraform output -raw claude_desktop_config"
echo ""
log_info "To SSH into the instance:"
echo "  $(terraform output -raw ssh_command)"
echo ""
log_info "To check server status after SSHing:"
echo "  sudo systemctl status claude-code-fastmcp"
echo "  sudo journalctl -u claude-code-fastmcp -f"
echo ""
log_warn "Note: The server may take 2-3 minutes to fully initialize on first boot."
log_info "Check health endpoint: curl $(terraform output -raw health_endpoint)"
echo ""

# Cleanup plan file
rm -f tfplan

log_info "Deployment script completed successfully!"
