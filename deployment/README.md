# FastMCP HTTP Server Deployment Guide

This guide covers deploying the Claude Code MCP server with FastMCP HTTP transport for remote access.

## Deployment Options

| Method | Best For | Requirements |
|--------|----------|--------------|
| [Terraform (Recommended)](#terraform-deployment) | New deployments, IaC | Terraform, AWS CLI |
| [AWS CLI](#aws-cli-deployment) | Quick provisioning, existing AWS account | AWS CLI only |
| [Manual Install](#manual-installation) | Existing EC2 | SSH access |

## Architecture

```
┌─────────────────────────────────────────────────────────────────────────────────┐
│                              AWS VPC (10.0.0.0/16)                               │
│  ┌───────────────────────────────────────────────────────────────────────────┐  │
│  │                        Public Subnet (10.0.1.0/24)                         │  │
│  │  ┌─────────────────────────────────────────────────────────────────────┐  │  │
│  │  │                        EC2 Instance (t3.medium)                      │  │  │
│  │  │  ┌──────────────────────────────────────────────────────────────┐   │  │  │
│  │  │  │                    Nginx (Optional)                           │   │  │  │
│  │  │  │                   (HTTPS Termination)                         │   │  │  │
│  │  │  │                        :443                                   │   │  │  │
│  │  │  └────────────────────────┬─────────────────────────────────────┘   │  │  │
│  │  │                           │                                          │  │  │
│  │  │  ┌────────────────────────▼─────────────────────────────────────┐   │  │  │
│  │  │  │              FastMCP HTTP Server                              │   │  │  │
│  │  │  │                      :3000                                    │   │  │  │
│  │  │  │  ┌───────────────────────────────────────────────────────┐   │   │  │  │
│  │  │  │  │  Authentication (API Key + User ID)                    │   │   │  │  │
│  │  │  │  │  Rate Limiting                                         │   │   │  │  │
│  │  │  │  │  Workspace Management                                  │   │   │  │  │
│  │  │  │  └───────────────────────────────────────────────────────┘   │   │  │  │
│  │  │  │  ┌───────────────────────────────────────────────────────┐   │   │  │  │
│  │  │  │  │  Tools: claude_code, file_upload, file_download...    │   │   │  │  │
│  │  │  │  └───────────────────────────────────────────────────────┘   │   │  │  │
│  │  │  └──────────────────────────────────────────────────────────────┘   │  │  │
│  │  │                                                                      │  │  │
│  │  │  ┌─────────────────────────────────────────────────────────────┐    │  │  │
│  │  │  │     EBS Data Volume (10GB) mounted at /workspace             │    │  │  │
│  │  │  │              /workspace/users/{userId}/                      │    │  │  │
│  │  │  │                  User Workspaces                             │    │  │  │
│  │  │  └─────────────────────────────────────────────────────────────┘    │  │  │
│  │  └─────────────────────────────────────────────────────────────────────┘  │  │
│  └───────────────────────────────────────────────────────────────────────────┘  │
│                                      │                                           │
│                           ┌──────────▼──────────┐                               │
│                           │   Internet Gateway   │                               │
│                           └──────────┬──────────┘                               │
└──────────────────────────────────────│──────────────────────────────────────────┘
                                       │
                            ┌──────────▼──────────┐
                            │     Elastic IP       │
                            │   (Static Public)    │
                            └─────────────────────┘
```

### Key Infrastructure Features

| Feature | Description |
|---------|-------------|
| **Elastic IP** | Static public IP that survives instance stop/start |
| **EBS Data Volume** | 10GB persistent storage at `/workspace` for user data (survives instance termination) |
| **Full VPC** | Isolated network (no default VPC required) |
| **Idempotent Scripts** | Safe to re-run multiple times without creating duplicates |
| **Automatic Rollback** | Update script rolls back on health check failure |

## Terraform Deployment

The recommended way to deploy is using Terraform, which creates all required AWS infrastructure automatically.

### Prerequisites

1. **Terraform** >= 1.5.0 ([Install](https://developer.hashicorp.com/terraform/install))
2. **AWS CLI** v2 ([Install](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html))
3. **AWS SSO profile** configured (or IAM credentials)

### Quick Deploy

```bash
# Clone repository (if not already)
git clone https://github.com/nathankwok/claude-code-mcp.git
cd claude-code-mcp

# Deploy to AWS
./deployment/scripts/deploy.sh --profile your-sso-profile
```

The script will:
1. Prompt for AWS SSO login
2. Create all infrastructure (VPC, subnet, security group, EC2)
3. Generate SSH key pair and save locally
4. Install and start the FastMCP server
5. Output connection information

### What Gets Created

| Resource | Name Pattern | Description |
|----------|--------------|-------------|
| VPC | `<instance-name>-vpc` | Dedicated network (10.0.0.0/16) |
| Subnet | `<instance-name>-public-subnet` | Public subnet (10.0.1.0/24) with internet access |
| Internet Gateway | `<instance-name>-igw` | Outbound connectivity |
| Route Table | `<instance-name>-public-rt` | Routes traffic to internet |
| Security Group | `<instance-name>-sg` | SSH (22) + HTTP (3000) access |
| **Elastic IP** | `<instance-name>-eip` | **Static public IP (survives stop/start)** |
| Key Pair | `<key-name>` | RSA 4096-bit SSH key |
| EC2 Instance | `<instance-name>` | t3.medium with Ubuntu 22.04 |
| **EBS Data Volume** | `<instance-name>-data` | **10GB persistent workspace storage** |

### Customization

Edit `deployment/terraform/terraform.tfvars` to customize:

```hcl
# Region and authentication
aws_region  = "us-west-1"
aws_profile = "your-sso-profile"

# Instance configuration
instance_type    = "t3.medium"    # Options: t3.small, t3.medium, t3.large
root_volume_size = 30             # GB (OS volume)
data_volume_size = 10             # GB (workspace volume, mounted at /workspace)

# SSH key location
private_key_path = "~/.ssh/code-mcp-key.pem"

# Optional: Set your own API key (leave empty to auto-generate)
# api_key = "your-secure-api-key-min-32-chars"

# Required: Claude CLI OAuth token for authentication
# Get your token from https://claude.ai/settings or your auth provider
claude_oauth_token = "your-claude-oauth-token"

# Access control (restrict in production)
ssh_allowed_cidrs  = ["0.0.0.0/0"]   # Your IP: ["1.2.3.4/32"]
http_allowed_cidrs = ["0.0.0.0/0"]   # Restrict as needed
```

### Post-Deployment

After deployment, get connection info:

```bash
cd deployment/terraform

# View deployment summary
terraform output deployment_summary

# Get API key (sensitive)
terraform output -raw api_key

# Get Claude Desktop config
terraform output -raw claude_desktop_config

# SSH into instance
$(terraform output -raw ssh_command)
```

### Teardown

To destroy all resources:

```bash
./deployment/scripts/destroy.sh --profile your-sso-profile
```

### Terraform Files Reference

| File | Purpose |
|------|---------|
| `versions.tf` | Provider versions (AWS, TLS, Local, Random) |
| `variables.tf` | Input variables with defaults |
| `main.tf` | AWS resources (VPC, Elastic IP, EBS, EC2) + user_data script |
| `outputs.tf` | Connection info, resource IDs, config snippets |

---

## AWS CLI Deployment

For users who prefer AWS CLI over Terraform, or don't have Terraform installed.

### Prerequisites

1. **AWS CLI** v2 ([Install](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html))
2. **AWS SSO profile** configured (or IAM credentials)

> **Note:** The script creates its own VPC infrastructure - no default VPC required!

### Quick Deploy

```bash
# Clone repository (if not already)
git clone https://github.com/nathankwok/claude-code-mcp.git
cd claude-code-mcp

# Provision EC2 instance
./deployment/scripts/provision-ec2.sh --profile your-sso-profile
```

### Options

| Option | Description | Default |
|--------|-------------|---------|
| `-p, --profile` | AWS SSO profile | `default` |
| `-r, --region` | AWS region | `us-west-1` |
| `-t, --instance-type` | EC2 instance type | `t3.medium` |
| `-n, --name` | Instance name tag | `code-mcp` |
| `-k, --key-name` | SSH key pair name | `<instance-name>-key` |
| `--repo` | GitHub repo URL (for forks) | `nathankwok/claude-code-mcp` |
| `--claude-token` | Claude OAuth token | `$CLAUDE_CODE_OAUTH_TOKEN` |
| `-s, --skip-sso` | Skip SSO login prompt | - |

### What Gets Created

| Resource | Name Pattern | Description |
|----------|--------------|-------------|
| VPC | `<instance-name>-vpc` | Dedicated network (10.0.0.0/16) |
| Subnet | `<instance-name>-subnet` | Public subnet (10.0.1.0/24) |
| Internet Gateway | `<instance-name>-igw` | Outbound connectivity |
| Route Table | `<instance-name>-rt` | Routes traffic to internet |
| Security Group | `<instance-name>-sg` | SSH (22) + HTTP (3000) access |
| **Elastic IP** | `<instance-name>-eip` | **Static public IP (survives stop/start)** |
| Key Pair | `<instance-name>-key` | RSA 4096-bit SSH key (saved to ~/.ssh/) |
| EC2 Instance | `<instance-name>` | t3.medium with Ubuntu 22.04 |
| **EBS Data Volume** | `<instance-name>-data` | **10GB persistent workspace storage** |

### State File

The provisioning script saves resource IDs to `deployment/provision-state.json`. This file:
- Enables the terminate script to find and delete all resources
- Contains instance-specific data (not committed to git)
- Is automatically created during provisioning and deleted during termination

### Idempotency

**The provisioning script is fully idempotent.** You can safely re-run it:
- After a failure (network error, timeout, etc.) - it will resume from where it left off
- To update an existing deployment - it will reuse existing resources
- Multiple times - it will never create duplicate resources

Each resource is checked by its Name tag before creation. If found, the existing resource is reused.

### Post-Deployment

After the instance launches, the install script runs automatically via cloud-init. This takes 2-3 minutes.

```bash
# Check if installation is complete
curl http://YOUR_IP:3000/health

# View install logs
ssh -i ~/.ssh/code-mcp-key.pem ubuntu@YOUR_IP 'sudo cat /var/log/claude-code-mcp-install.log'

# Get your API key
ssh -i ~/.ssh/code-mcp-key.pem ubuntu@YOUR_IP 'sudo cat /etc/claude-code-mcp/fastmcp.env | grep API_KEY'
```

### Claude CLI Authentication

**Recommended: Pass OAuth token during provisioning**

```bash
./deployment/scripts/provision-ec2.sh \
  --profile your-sso-profile \
  --claude-token "your-claude-oauth-token"
```

Or set the environment variable before running:
```bash
export CLAUDE_CODE_OAUTH_TOKEN="your-claude-oauth-token"
./deployment/scripts/provision-ec2.sh --profile your-sso-profile
```

**Alternative: Manual authentication (if token not provided)**

If you didn't provide the token during provisioning:

```bash
# SSH into the instance
ssh -i ~/.ssh/code-mcp-key.pem ubuntu@YOUR_IP

# Option 1: Add token to environment file (recommended)
sudo nano /etc/claude-code-mcp/fastmcp.env
# Add: CLAUDE_CODE_OAUTH_TOKEN=your-claude-oauth-token
sudo systemctl restart claude-code-fastmcp

# Option 2: Authenticate interactively (legacy)
sudo -u claude claude
# Follow the prompts - token saved to /opt/claude-code-mcp/.claude/
```

### Teardown

To terminate ALL resources and return to pre-provisioning state:

```bash
# Delete everything including data volume
./deployment/scripts/terminate-ec2.sh --profile your-sso-profile --name code-mcp

# Keep data volume for reattachment to future instance
./deployment/scripts/terminate-ec2.sh --profile your-sso-profile --name code-mcp --keep-data
```

This will delete (in correct dependency order):
1. Release Elastic IP
2. Terminate EC2 instance
3. Delete data volume (unless `--keep-data` is specified)
4. Delete security group
5. Delete key pair from AWS
6. Delete route table
7. Delete subnet
8. Delete internet gateway
9. Delete VPC
10. Delete state file
11. Prompt to delete local SSH key

See [Data Persistence and Redeployment](#data-persistence-and-redeployment) for more details on preserving workspace data across redeploys.

---

## Manual Installation

For existing EC2 instances or non-Terraform deployments.

### Prerequisites

- Ubuntu 22.04 LTS or Amazon Linux 2023
- Root or sudo access
- Open port 3000 (or 443 for HTTPS)

### One-Line Install

```bash
curl -fsSL https://raw.githubusercontent.com/nathankwok/claude-code-mcp/main/deployment/scripts/install-fastmcp.sh | sudo bash
```

### Manual Installation

```bash
# Clone repository
git clone https://github.com/nathankwok/claude-code-mcp.git
cd claude-code-mcp

# Run install script
sudo ./deployment/scripts/install-fastmcp.sh
```

## Configuration

### Environment Variables

Configuration is stored in `/etc/claude-code-mcp/fastmcp.env`:

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `API_KEY` | Yes | - | API key (min 32 chars) |
| `CLAUDE_CODE_OAUTH_TOKEN` | Yes | - | Claude CLI OAuth token for authentication |
| `PORT` | No | 3000 | Server port |
| `HOST` | No | 0.0.0.0 | Bind address |
| `WORKSPACE_BASE_DIR` | No | /workspace/users | User workspaces |
| `MAX_WORKSPACE_SIZE` | No | 1073741824 | Max workspace size (1GB) |
| `MAX_FILES` | No | 10000 | Max files per workspace |
| `RATE_LIMIT_MAX` | No | 100 | Requests per window |
| `RATE_LIMIT_WINDOW` | No | 60000 | Rate limit window (ms) |
| `CORS_ORIGIN` | No | * | CORS origin |

### Generating a New API Key

```bash
# Generate a secure API key
openssl rand -base64 32

# Update configuration
sudo nano /etc/claude-code-mcp/fastmcp.env

# Restart service
sudo systemctl restart claude-code-fastmcp
```

## Service Management

```bash
# Start service
sudo systemctl start claude-code-fastmcp

# Stop service
sudo systemctl stop claude-code-fastmcp

# Restart service
sudo systemctl restart claude-code-fastmcp

# Check status
sudo systemctl status claude-code-fastmcp

# View logs
sudo journalctl -u claude-code-fastmcp -f
```

## HTTPS with Nginx

For production, configure Nginx as a reverse proxy with SSL termination.

### Install Nginx and Certbot

```bash
# Ubuntu
sudo apt install nginx certbot python3-certbot-nginx

# Amazon Linux 2023
sudo dnf install nginx certbot python3-certbot-nginx
```

### Nginx Configuration

Create `/etc/nginx/sites-available/claude-code-mcp`:

```nginx
server {
    listen 80;
    server_name your-domain.com;

    location / {
        return 301 https://$server_name$request_uri;
    }
}

server {
    listen 443 ssl http2;
    server_name your-domain.com;

    ssl_certificate /etc/letsencrypt/live/your-domain.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/your-domain.com/privkey.pem;

    # SSL settings
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers on;
    ssl_ciphers ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256;

    location / {
        proxy_pass http://127.0.0.1:3000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_cache_bypass $http_upgrade;

        # Timeout for long-running Claude operations
        proxy_read_timeout 1800s;
        proxy_send_timeout 1800s;
    }
}
```

### Enable and Get Certificate

```bash
# Enable site
sudo ln -s /etc/nginx/sites-available/claude-code-mcp /etc/nginx/sites-enabled/

# Test configuration
sudo nginx -t

# Get SSL certificate
sudo certbot --nginx -d your-domain.com

# Restart Nginx
sudo systemctl restart nginx
```

## Client Configuration

### Claude Desktop

Add to `claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "claude-code-remote": {
      "url": "https://your-domain.com/mcp",
      "headers": {
        "x-api-key": "your-api-key-here",
        "x-user-id": "your-username"
      }
    }
  }
}
```

### cURL Testing

```bash
# Health check
curl https://your-domain.com/health

# List tools (MCP protocol)
curl -X POST https://your-domain.com/mcp \
  -H "Content-Type: application/json" \
  -H "x-api-key: your-api-key" \
  -H "x-user-id: testuser" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
```

## Security Considerations

### Firewall Configuration

```bash
# Ubuntu (UFW)
sudo ufw allow 22    # SSH
sudo ufw allow 443   # HTTPS
sudo ufw enable

# Amazon Linux (firewalld)
sudo firewall-cmd --permanent --add-service=ssh
sudo firewall-cmd --permanent --add-service=https
sudo firewall-cmd --reload
```

### AWS Security Group

Inbound rules:
- SSH (22) from your IP
- HTTPS (443) from 0.0.0.0/0 (or restrict to your IPs)

### Best Practices

1. **Use HTTPS in production** - Always use Nginx with SSL termination
2. **Restrict API access** - Use specific IPs in ALLOWED_ORIGINS
3. **Rotate API keys** - Periodically generate new API keys
4. **Monitor logs** - Set up log aggregation and alerting
5. **Update regularly** - Keep Node.js and dependencies updated

## Monitoring

### Health Check Endpoint

```bash
curl http://localhost:3000/health
```

Returns:
```json
{"status": "ok", "version": "2.0.0"}
```

### Log Analysis

```bash
# View real-time logs
sudo journalctl -u claude-code-fastmcp -f

# View recent errors
sudo journalctl -u claude-code-fastmcp --since "1 hour ago" | grep -i error

# Export logs
sudo journalctl -u claude-code-fastmcp --since today > /tmp/logs.txt
```

## Troubleshooting

### Service Won't Start

```bash
# Check service status
sudo systemctl status claude-code-fastmcp

# Check logs
sudo journalctl -u claude-code-fastmcp -n 50

# Verify configuration
cat /etc/claude-code-mcp/fastmcp.env
```

### Authentication Errors

1. Verify API key matches exactly
2. Check header names are lowercase (`x-api-key`, `x-user-id`)
3. Ensure rate limit not exceeded

### Connection Issues

1. Check firewall allows port 3000/443
2. Verify Nginx is running and configured
3. Test localhost first: `curl http://localhost:3000/health`

### Workspace Quota Exceeded

```bash
# Check workspace size
du -sh /workspace/users/*

# Clean up specific workspace
rm -rf /workspace/users/username/*
```

### Update Failures

**Update failed but rolled back (Exit code 1)**
```bash
# Check what went wrong
sudo cat /var/log/claude-code-mcp-update.log

# Check service status
sudo systemctl status claude-code-fastmcp

# Service should be running with previous version
curl http://localhost:3000/health
```

**Update and rollback both failed (Exit code 2)**
```bash
# This requires manual intervention
sudo journalctl -u claude-code-fastmcp -n 100

# Try manual recovery
cd /opt/claude-code-mcp
sudo -u claude git status
sudo -u claude git log --oneline -5

# Reset to a known good commit
sudo systemctl stop claude-code-fastmcp
sudo -u claude git reset --hard <known-good-commit>
sudo -u claude npm ci
sudo -u claude npm run build
sudo -u claude npm prune --production
sudo systemctl start claude-code-fastmcp
```

**Cannot connect for remote update**
```bash
# Verify instance is running
aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=code-mcp" "Name=instance-state-name,Values=running" \
  --query 'Reservations[0].Instances[0].PublicIpAddress' \
  --profile your-profile

# Check SSH key exists
ls -la ~/.ssh/code-mcp-key.pem

# Try manual SSH
ssh -i ~/.ssh/code-mcp-key.pem ubuntu@YOUR_IP
```

## Updating the Server

The FastMCP server includes automated update scripts with health checks and automatic rollback on failure.

### Remote Update (from local machine)

Trigger an update on the deployed server from your local machine:

```bash
# Basic update
./deployment/scripts/update-remote.sh

# With options
./deployment/scripts/update-remote.sh \
  --profile your-sso-profile \
  --region us-west-1 \
  --name code-mcp

# Force rebuild even if already at latest commit
./deployment/scripts/update-remote.sh --force
```

The script:
1. Connects to the instance via SSH (uses `provision-state.json` or AWS CLI to find instance)
2. Runs the update script on the server
3. Verifies health check after update

### On-Instance Update (SSH into server)

If you're already SSHed into the server:

```bash
# Run update
sudo /opt/claude-code-mcp/deployment/scripts/update-server.sh

# Force rebuild even if at latest commit
sudo /opt/claude-code-mcp/deployment/scripts/update-server.sh --force
```

### Update Features

| Feature | Description |
|---------|-------------|
| **Automatic Rollback** | If health check fails after update, automatically rolls back to previous version |
| **Skip if up-to-date** | Checks if already at latest commit before updating |
| **Health Checks** | Verifies service is healthy before and after update |
| **Logging** | All update operations logged to `/var/log/claude-code-mcp-update.log` |
| **Deploy Branch** | Always pulls from the `deploy` branch |

### Update Exit Codes

| Code | Meaning |
|------|---------|
| 0 | Success (updated or already up to date) |
| 1 | Update failed, but rolled back to previous version |
| 2 | Update and rollback both failed - manual intervention required |

### View Update Logs

```bash
# View update log
sudo cat /var/log/claude-code-mcp-update.log

# Follow log in real-time
sudo tail -f /var/log/claude-code-mcp-update.log

# View service logs after update
sudo journalctl -u claude-code-fastmcp -n 50
```

### Manual Update (Alternative)

If you need to update manually without the script:

```bash
cd /opt/claude-code-mcp
sudo -u claude git fetch origin deploy
sudo -u claude git reset --hard origin/deploy
sudo -u claude npm ci
sudo -u claude npm run build
sudo -u claude npm prune --production
sudo systemctl restart claude-code-fastmcp
```

---

## Data Persistence and Redeployment

### EBS Data Volume Persistence

The EBS data volume (mounted at `/workspace`) is configured to **persist across instance terminations**. This means:

- Your workspace data survives when you terminate and re-provision the instance
- The volume has `DeleteOnTermination=false` set by default
- Re-running `provision-ec2.sh` will find and reattach the existing volume by its Name tag

### Terminate Options

**Full cleanup (delete everything including data):**
```bash
./deployment/scripts/terminate-ec2.sh --profile your-sso-profile
```

**Keep data volume for reuse:**
```bash
./deployment/scripts/terminate-ec2.sh --profile your-sso-profile --keep-data
```

With `--keep-data`:
- The EBS data volume is preserved
- All other resources are deleted (VPC, instance, security group, etc.)
- When you re-run `provision-ec2.sh`, it will find and reattach the preserved volume
- Your `/workspace` data will be available on the new instance

### Re-Provisioning with Existing Data

```bash
# 1. Terminate with --keep-data
./deployment/scripts/terminate-ec2.sh --profile your-sso-profile --keep-data

# 2. Make changes to the codebase if needed...

# 3. Re-provision - existing data volume will be automatically reattached
./deployment/scripts/provision-ec2.sh --profile your-sso-profile
```

### Elastic IP Persistence

The Elastic IP is also managed with Name tags, allowing it to be reused across terminate/provision cycles (as long as you don't release it). This provides:

- Same static IP address for your MCP endpoint
- No need to update Claude Desktop configuration
- DNS records remain valid (if you're using a custom domain)

### Important Notes

| Resource | Default Behavior | With --keep-data |
|----------|------------------|------------------|
| EC2 Instance | Terminated | Terminated |
| EBS Data Volume | Deleted | **Preserved** |
| Elastic IP | Released | Released |
| VPC + Networking | Deleted | Deleted |
| SSH Key Pair | Deleted from AWS | Deleted from AWS |
| Local SSH Key | Prompt to delete | Prompt to delete |
