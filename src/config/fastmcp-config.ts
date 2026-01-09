import { config } from 'dotenv';
import { FastMCPConfig } from '../types/fastmcp-types.js';

// Load .env file if exists
config();

/**
 * Load and validate FastMCP server configuration from environment
 * Throws error if required variables are missing or invalid
 */
export function loadFastMCPConfig(): FastMCPConfig {
  // Required variables
  const apiKey = process.env.API_KEY;
  if (!apiKey) {
    throw new Error('API_KEY environment variable is required');
  }
  if (apiKey.length < 32) {
    throw new Error('API_KEY must be at least 32 characters for security');
  }

  // Optional variables with defaults
  const port = parseInt(process.env.PORT || '3000', 10);
  if (isNaN(port) || port < 1 || port > 65535) {
    throw new Error('PORT must be a valid port number (1-65535)');
  }

  const host = process.env.HOST || '0.0.0.0';

  // Default to ./workspaces for dev, /workspace/users for production
  const defaultWorkspaceDir = process.env.NODE_ENV === 'production'
    ? '/workspace/users'
    : './workspaces';
  const workspaceBaseDir = process.env.WORKSPACE_BASE_DIR || defaultWorkspaceDir;

  const maxWorkspaceSize = parseInt(
    process.env.MAX_WORKSPACE_SIZE || '1073741824',
    10
  );
  if (isNaN(maxWorkspaceSize) || maxWorkspaceSize < 0) {
    throw new Error('MAX_WORKSPACE_SIZE must be a positive number (bytes)');
  }

  const maxFiles = parseInt(process.env.MAX_FILES || '10000', 10);
  if (isNaN(maxFiles) || maxFiles < 0) {
    throw new Error('MAX_FILES must be a positive number');
  }

  const rateLimitMax = parseInt(process.env.RATE_LIMIT_MAX || '100', 10);
  if (isNaN(rateLimitMax) || rateLimitMax < 1) {
    throw new Error('RATE_LIMIT_MAX must be a positive number');
  }

  const rateLimitWindow = parseInt(
    process.env.RATE_LIMIT_WINDOW || '60000',
    10
  );
  if (isNaN(rateLimitWindow) || rateLimitWindow < 1) {
    throw new Error('RATE_LIMIT_WINDOW must be a positive number (milliseconds)');
  }

  const corsOrigin = process.env.CORS_ORIGIN || '*';

  const allowedOrigins = process.env.ALLOWED_ORIGINS
    ? process.env.ALLOWED_ORIGINS.split(',').map(o => o.trim())
    : [];

  // Warn on insecure settings
  if (corsOrigin === '*') {
    console.warn('[Config] Warning: CORS_ORIGIN is set to "*" (allow all). Consider restricting in production.');
  }
  if (host === '0.0.0.0') {
    console.warn('[Config] Warning: HOST is set to "0.0.0.0" (all interfaces). Ensure firewall is configured.');
  }

  return {
    port,
    host,
    apiKey,
    workspaceBaseDir,
    maxWorkspaceSize,
    maxFiles,
    rateLimitMax,
    rateLimitWindow,
    corsOrigin,
    allowedOrigins,
  };
}

/**
 * Log configuration at startup (redacting sensitive values)
 */
export function logConfig(config: FastMCPConfig): void {
  console.error('[Config] FastMCP Server Configuration:');
  console.error(`  - Port: ${config.port}`);
  console.error(`  - Host: ${config.host}`);
  console.error(`  - API Key: ${config.apiKey.substring(0, 8)}...`);
  console.error(`  - Workspace Dir: ${config.workspaceBaseDir}`);
  console.error(`  - Max Workspace Size: ${(config.maxWorkspaceSize / 1024 / 1024).toFixed(1)}MB`);
  console.error(`  - Max Files: ${config.maxFiles}`);
  console.error(`  - Rate Limit: ${config.rateLimitMax} req/${config.rateLimitWindow / 1000}s`);
  console.error(`  - CORS Origin: ${config.corsOrigin}`);
  if (config.allowedOrigins.length > 0) {
    console.error(`  - Allowed Origins: ${config.allowedOrigins.join(', ')}`);
  }
}
