#!/bin/bash
# Claude Code MCP FastMCP Server - Update Script
# Reason: Update server to latest code from deploy branch with automatic rollback on failure
# Run this on the EC2 instance: sudo /opt/claude-code-mcp/deployment/scripts/update-server.sh

set -e

# Configuration
INSTALL_DIR="/opt/claude-code-mcp"
SERVICE_NAME="claude-code-fastmcp"
SERVICE_USER="claude"
HEALTH_URL="http://localhost:3000/health"
LOG_FILE="/var/log/claude-code-mcp-update.log"
TARGET_BRANCH="deploy"
PREVIOUS_COMMIT=""

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Logging functions
# Reason: Log to both console and file with timestamps for debugging
log() {
    local msg="[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
    echo -e "${BLUE}[INFO]${NC} $*"
    echo "$msg" >> "$LOG_FILE"
}

log_error() {
    local msg="[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ERROR: $*"
    echo -e "${RED}[ERROR]${NC} $*" >&2
    echo "$msg" >> "$LOG_FILE"
}

log_success() {
    local msg="[$(date -u +%Y-%m-%dT%H:%M:%SZ)] SUCCESS: $*"
    echo -e "${GREEN}[SUCCESS]${NC} $*"
    echo "$msg" >> "$LOG_FILE"
}

log_warn() {
    local msg="[$(date -u +%Y-%m-%dT%H:%M:%SZ)] WARNING: $*"
    echo -e "${YELLOW}[WARN]${NC} $*"
    echo "$msg" >> "$LOG_FILE"
}

# Health check function
# Reason: Verify service is responding before and after updates
check_health() {
    curl -sf "$HEALTH_URL" > /dev/null 2>&1
}

# Rollback function - restores previous commit and rebuilds
# Reason: Automatic recovery when new code fails health checks
rollback() {
    if [[ -z "$PREVIOUS_COMMIT" ]]; then
        log_error "No previous commit saved, cannot rollback"
        return 1
    fi

    log "Rolling back to previous commit: $PREVIOUS_COMMIT"

    cd "$INSTALL_DIR"
    sudo -u "$SERVICE_USER" git reset --hard "$PREVIOUS_COMMIT"

    log "Rebuilding previous version..."
    sudo -u "$SERVICE_USER" npm ci
    sudo -u "$SERVICE_USER" npm run build
    sudo -u "$SERVICE_USER" npm prune --production

    log "Restarting service with previous version..."
    sudo systemctl start "$SERVICE_NAME"

    sleep 5

    if check_health; then
        log_success "Rollback successful - service restored to $PREVIOUS_COMMIT"
        return 0
    else
        log_error "Rollback failed - service still unhealthy!"
        return 1
    fi
}

# Usage information
usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Update Claude Code MCP FastMCP server to latest code from deploy branch"
    echo ""
    echo "Options:"
    echo "  -h, --help     Show this help message"
    echo "  -f, --force    Force update even if already at latest commit"
    echo ""
    echo "Exit Codes:"
    echo "  0 - Success (update completed or already up to date)"
    echo "  1 - Update failed, rolled back to previous version"
    echo "  2 - Update and rollback both failed - manual intervention required"
    echo ""
    echo "Logs:"
    echo "  Update log: $LOG_FILE"
    echo "  Service log: sudo journalctl -u $SERVICE_NAME -f"
    echo ""
}

# Main update flow
main() {
    local FORCE_UPDATE=false

    # Parse arguments
    while [[ "$#" -gt 0 ]]; do
        case $1 in
            -h|--help)
                usage
                exit 0
                ;;
            -f|--force)
                FORCE_UPDATE=true
                shift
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
    echo "║          Claude Code MCP FastMCP Server - Update Script                      ║"
    echo "╚══════════════════════════════════════════════════════════════════════════════╝"
    echo ""

    log "=== Starting update ==="

    # Ensure log file exists and is writable
    sudo touch "$LOG_FILE"
    sudo chmod 644 "$LOG_FILE"

    cd "$INSTALL_DIR"

    # Save current commit for rollback
    PREVIOUS_COMMIT=$(sudo -u "$SERVICE_USER" git rev-parse HEAD)
    log "Current commit (for rollback): $PREVIOUS_COMMIT"

    # Pre-update health check
    if check_health; then
        log "Pre-update health check: OK"
    else
        log_warn "Pre-update health check: FAILED (service may be down)"
    fi

    # Check for updates
    log "Fetching latest code from origin/$TARGET_BRANCH..."
    sudo -u "$SERVICE_USER" git fetch origin "$TARGET_BRANCH"
    LOCAL_COMMIT=$(sudo -u "$SERVICE_USER" git rev-parse HEAD)
    REMOTE_COMMIT=$(sudo -u "$SERVICE_USER" git rev-parse "origin/$TARGET_BRANCH")

    if [[ "$LOCAL_COMMIT" == "$REMOTE_COMMIT" ]] && [[ "$FORCE_UPDATE" != "true" ]]; then
        log "Already up to date (commit: ${LOCAL_COMMIT:0:8})"
        log "=== No update needed ==="
        exit 0
    fi

    if [[ "$FORCE_UPDATE" == "true" ]] && [[ "$LOCAL_COMMIT" == "$REMOTE_COMMIT" ]]; then
        log_warn "Force update requested - rebuilding even though already at latest commit"
    else
        log "Update available: ${LOCAL_COMMIT:0:8} -> ${REMOTE_COMMIT:0:8}"
    fi

    # Stop service
    log "Stopping service..."
    sudo systemctl stop "$SERVICE_NAME"

    # Pull latest code from deploy branch
    log "Pulling latest code from $TARGET_BRANCH branch..."
    sudo -u "$SERVICE_USER" git reset --hard "origin/$TARGET_BRANCH"

    # Show what changed
    log "Commit message: $(sudo -u "$SERVICE_USER" git log -1 --pretty=%s)"

    # Install dependencies
    log "Installing dependencies..."
    sudo -u "$SERVICE_USER" npm ci

    # Build
    log "Building application..."
    sudo -u "$SERVICE_USER" npm run build

    # Prune dev dependencies
    log "Pruning dev dependencies..."
    sudo -u "$SERVICE_USER" npm prune --production

    # Start service
    log "Starting service..."
    sudo systemctl start "$SERVICE_NAME"

    # Wait for service to be ready
    log "Waiting for service to start..."
    sleep 5

    # Post-update health check with retries
    # Reason: Give the service time to fully initialize before declaring failure
    RETRIES=6
    for i in $(seq 1 $RETRIES); do
        if check_health; then
            log_success "Service is healthy after update"
            log "=== Update completed successfully ==="
            echo ""
            echo "Updated to: $(sudo -u "$SERVICE_USER" git log -1 --pretty='%h %s')"
            echo ""
            exit 0
        fi
        log "Health check attempt $i/$RETRIES failed, retrying in 5s..."
        sleep 5
    done

    # Health check failed - attempt rollback
    log_error "Service failed health check after update!"
    log "Attempting automatic rollback..."

    sudo systemctl stop "$SERVICE_NAME"

    if rollback; then
        log "=== Update failed, rolled back to previous version ==="
        echo ""
        echo "Update failed! Service has been rolled back to: ${PREVIOUS_COMMIT:0:8}"
        echo "Check the logs for more details:"
        echo "  Update log: $LOG_FILE"
        echo "  Service log: sudo journalctl -u $SERVICE_NAME -n 50"
        echo ""
        exit 1
    else
        log_error "=== Update and rollback both failed! Manual intervention required ==="
        echo ""
        echo "CRITICAL: Both update and rollback failed!"
        echo "Manual intervention required. Check:"
        echo "  Update log: $LOG_FILE"
        echo "  Service log: sudo journalctl -u $SERVICE_NAME -n 50"
        echo ""
        exit 2
    fi
}

main "$@"
