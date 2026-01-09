#!/bin/bash
# Claude Code MCP FastMCP Server Installation Script
# Tested on Ubuntu 22.04 LTS / Amazon Linux 2023
set -e

echo "=== Claude Code MCP FastMCP Server Installation ==="

# Configuration
INSTALL_DIR="/opt/claude-code-mcp"
CONFIG_DIR="/etc/claude-code-mcp"
WORKSPACE_DIR="/workspace/users"
SERVICE_USER="claude"
NODE_VERSION="20"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Check if running as root
if [[ $EUID -ne 0 ]]; then
   log_error "This script must be run as root (use sudo)"
   exit 1
fi

# Detect OS
if [ -f /etc/os-release ]; then
    . /etc/os-release
    OS=$ID
else
    log_error "Cannot detect OS"
    exit 1
fi

log_info "Detected OS: $OS"

# Install Node.js
log_info "Installing Node.js ${NODE_VERSION}..."
if [ "$OS" == "ubuntu" ] || [ "$OS" == "debian" ]; then
    curl -fsSL https://deb.nodesource.com/setup_${NODE_VERSION}.x | bash -
    apt-get install -y nodejs
elif [ "$OS" == "amzn" ]; then
    # Amazon Linux 2023
    dnf install -y nodejs${NODE_VERSION}
else
    log_warn "Unsupported OS. Please install Node.js ${NODE_VERSION} manually."
fi

node --version
npm --version

# Create service user
# Reason: Using --create-home ensures the home directory exists for Claude CLI auth token persistence
log_info "Creating service user: ${SERVICE_USER}..."
if ! id -u ${SERVICE_USER} &>/dev/null; then
    useradd --system --shell /bin/bash --home-dir ${INSTALL_DIR} --create-home ${SERVICE_USER}
fi

# Create directories
log_info "Creating directories..."
mkdir -p ${INSTALL_DIR}
mkdir -p ${CONFIG_DIR}
mkdir -p ${WORKSPACE_DIR}

# Clone or copy application
log_info "Installing application..."
if [ -d ".git" ]; then
    # If running from repo directory
    cp -r . ${INSTALL_DIR}/
else
    # Clone from GitHub
    git clone https://github.com/nathankwok/claude-code-mcp.git ${INSTALL_DIR}
fi

cd ${INSTALL_DIR}

# Install dependencies and build
# Reason: npm ci (without --production) installs devDependencies needed for TypeScript build
#         After building, npm prune --production removes devDependencies to reduce disk usage
log_info "Installing npm dependencies..."
npm ci

log_info "Building TypeScript..."
npm run build

log_info "Removing dev dependencies..."
npm prune --production

# Generate API key if not exists
if [ ! -f "${CONFIG_DIR}/fastmcp.env" ]; then
    log_info "Generating configuration..."
    API_KEY=$(openssl rand -base64 32 | tr -d '\n')

    cat > ${CONFIG_DIR}/fastmcp.env << EOF
# Claude Code MCP FastMCP Configuration
# Generated on $(date)

# API Key (REQUIRED - keep this secret!)
API_KEY=${API_KEY}

# Server settings
PORT=3000
HOST=0.0.0.0

# Workspace settings
WORKSPACE_BASE_DIR=${WORKSPACE_DIR}
MAX_WORKSPACE_SIZE=1073741824
MAX_FILES=10000

# Rate limiting
RATE_LIMIT_MAX=100
RATE_LIMIT_WINDOW=60000

# CORS (restrict in production)
CORS_ORIGIN=*

# Environment
NODE_ENV=production
EOF

    chmod 600 ${CONFIG_DIR}/fastmcp.env
    log_info "API Key generated and saved to ${CONFIG_DIR}/fastmcp.env"
    log_warn "IMPORTANT: Save this API key securely!"
    echo ""
    echo "Your API Key: ${API_KEY}"
    echo ""
fi

# Install Claude CLI
log_info "Installing Claude CLI..."
if ! command -v claude &> /dev/null; then
    npm install -g @anthropic-ai/claude-code
    log_info "Claude CLI installed"
else
    log_info "Claude CLI already installed"
fi

# Set permissions
log_info "Setting permissions..."
chown -R ${SERVICE_USER}:${SERVICE_USER} ${INSTALL_DIR}
chown -R ${SERVICE_USER}:${SERVICE_USER} ${WORKSPACE_DIR}
chown -R ${SERVICE_USER}:${SERVICE_USER} ${CONFIG_DIR}

# Install systemd service
log_info "Installing systemd service..."
cp ${INSTALL_DIR}/deployment/systemd/claude-code-fastmcp.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable claude-code-fastmcp

# Start service
log_info "Starting service..."
systemctl start claude-code-fastmcp

# Wait and check status
sleep 3
if systemctl is-active --quiet claude-code-fastmcp; then
    log_info "Service is running!"
else
    log_error "Service failed to start. Check: journalctl -u claude-code-fastmcp"
    exit 1
fi

# Test health endpoint
log_info "Testing health endpoint..."
if curl -s http://localhost:3000/health | grep -q "ok\|status"; then
    log_info "Health check passed!"
else
    log_warn "Health check may have failed. Verify manually."
fi

echo ""
echo "=== Installation Complete ==="
echo ""
echo "Service status: systemctl status claude-code-fastmcp"
echo "View logs:      journalctl -u claude-code-fastmcp -f"
echo "Configuration:  ${CONFIG_DIR}/fastmcp.env"
echo ""
echo "MCP Endpoint:   http://YOUR_IP:3000/mcp"
echo "Health Check:   http://YOUR_IP:3000/health"
echo ""
echo "API Key is in: ${CONFIG_DIR}/fastmcp.env"
echo ""
log_warn "Remember to configure your firewall and consider using Nginx for HTTPS!"
echo ""
log_info "=== Claude CLI Authentication ==="
echo "To authenticate Claude CLI for the service user, run:"
echo "  sudo -u ${SERVICE_USER} claude"
echo ""
echo "The auth token will be saved to: ${INSTALL_DIR}/.claude/"
echo "This only needs to be done once - the token persists across reboots."
