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
┌─────────────────────────────────────────────────────────────┐
│                        AWS EC2 Instance                      │
│  ┌─────────────────────────────────────────────────────────┐│
│  │                    Nginx (Optional)                      ││
│  │                   (HTTPS Termination)                    ││
│  │                        :443                              ││
│  └────────────────────────┬────────────────────────────────┘│
│                           │                                  │
│  ┌────────────────────────▼────────────────────────────────┐│
│  │              FastMCP HTTP Server                         ││
│  │                      :3000                               ││
│  │  ┌─────────────────────────────────────────────────────┐││
│  │  │  Authentication (API Key + User ID)                 │││
│  │  │  Rate Limiting                                      │││
│  │  │  Workspace Management                               │││
│  │  └─────────────────────────────────────────────────────┘││
│  │  ┌─────────────────────────────────────────────────────┐││
│  │  │  Tools: claude_code, file_upload, file_download...  │││
│  │  └─────────────────────────────────────────────────────┘││
│  └─────────────────────────────────────────────────────────┘│
│                           │                                  │
│  ┌────────────────────────▼────────────────────────────────┐│
│  │              /workspace/users/{userId}/                  ││
│  │                  User Workspaces                         ││
│  └─────────────────────────────────────────────────────────┘│
└─────────────────────────────────────────────────────────────┘
```

## Terraform Deployment

The recommended way to deploy is using Terraform, which creates all required AWS infrastructure automatically.

### Prerequisites

1. **Terraform** >= 1.5.0 ([Install](https://developer.hashicorp.com/terraform/install))
2. **AWS CLI** v2 ([Install](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html))
3. **AWS SSO profile** configured (or IAM credentials)

### Quick Deploy

```bash
# Clone repository (if not already)
git clone https://github.com/steipete/claude-code-mcp.git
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

| Resource | Description |
|----------|-------------|
| VPC | Dedicated network (10.0.0.0/16) |
| Subnet | Public subnet with internet access |
| Internet Gateway | Outbound connectivity |
| Security Group | SSH (22) + HTTP (3000) access |
| Key Pair | RSA 4096-bit SSH key |
| EC2 Instance | t3.medium with Ubuntu 22.04 |

### Customization

Edit `deployment/terraform/terraform.tfvars` to customize:

```hcl
# Region and authentication
aws_region  = "us-west-2"
aws_profile = "your-sso-profile"

# Instance configuration
instance_type    = "t3.medium"    # Options: t3.small, t3.medium, t3.large
root_volume_size = 30             # GB

# SSH key location
private_key_path = "~/.ssh/claude-code-mcp-key.pem"

# Optional: Set your own API key (leave empty to auto-generate)
# api_key = "your-secure-api-key-min-32-chars"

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
| `main.tf` | AWS resources + user_data script |
| `outputs.tf` | Connection info and config snippets |

---

## AWS CLI Deployment

For users who prefer AWS CLI over Terraform, or don't have Terraform installed.

### Prerequisites

1. **AWS CLI** v2 ([Install](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html))
2. **AWS SSO profile** configured (or IAM credentials)
3. **Default VPC** in target region (most AWS accounts have this)

### Quick Deploy

```bash
# Clone repository (if not already)
git clone https://github.com/steipete/claude-code-mcp.git
cd claude-code-mcp

# Provision EC2 instance
./deployment/scripts/provision-ec2.sh --profile your-sso-profile
```

### Options

| Option | Description | Default |
|--------|-------------|---------|
| `-p, --profile` | AWS SSO profile | `default` |
| `-r, --region` | AWS region | `us-west-2` |
| `-t, --instance-type` | EC2 instance type | `t3.medium` |
| `-n, --name` | Instance name tag | `claude-code-mcp` |
| `-k, --key-name` | SSH key pair name | `claude-code-mcp-key` |
| `--repo` | GitHub repo URL (for forks) | `nathankwok/claude-code-mcp` |
| `-s, --skip-sso` | Skip SSO login prompt | - |

### What Gets Created

| Resource | Description |
|----------|-------------|
| Security Group | SSH (22) + HTTP (3000) in default VPC |
| Key Pair | RSA 4096-bit SSH key (saved to ~/.ssh/) |
| EC2 Instance | t3.medium with Ubuntu 22.04 |

### Post-Deployment

After the instance launches, the install script runs automatically via cloud-init. This takes 2-3 minutes.

```bash
# Check if installation is complete
curl http://YOUR_IP:3000/health

# View install logs
ssh -i ~/.ssh/claude-code-mcp-key.pem ubuntu@YOUR_IP 'sudo cat /var/log/claude-code-mcp-install.log'

# Get your API key
ssh -i ~/.ssh/claude-code-mcp-key.pem ubuntu@YOUR_IP 'sudo cat /etc/claude-code-mcp/fastmcp.env | grep API_KEY'
```

### Claude CLI Authentication

After installation, you must authenticate the Claude CLI manually:

```bash
# SSH into the instance
ssh -i ~/.ssh/claude-code-mcp-key.pem ubuntu@YOUR_IP

# Authenticate as the service user
sudo -u claude claude

# Follow the interactive prompts to authenticate
# The token is saved to /opt/claude-code-mcp/.claude/ and persists across reboots
```

### Teardown

To terminate the EC2 instance and cleanup resources:

```bash
./deployment/scripts/terminate-ec2.sh --profile your-sso-profile --name claude-code-mcp
```

This will:
1. Terminate the EC2 instance
2. Delete the security group
3. Delete the key pair from AWS
4. Remind you to delete the local SSH key

---

## Manual Installation

For existing EC2 instances or non-Terraform deployments.

### Prerequisites

- Ubuntu 22.04 LTS or Amazon Linux 2023
- Root or sudo access
- Open port 3000 (or 443 for HTTPS)

### One-Line Install

```bash
curl -fsSL https://raw.githubusercontent.com/steipete/claude-code-mcp/main/deployment/scripts/install-fastmcp.sh | sudo bash
```

### Manual Installation

```bash
# Clone repository
git clone https://github.com/steipete/claude-code-mcp.git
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

## Updating

```bash
cd /opt/claude-code-mcp
sudo git pull origin main
sudo npm ci
sudo npm run build
sudo npm prune --production
sudo systemctl restart claude-code-fastmcp
```
