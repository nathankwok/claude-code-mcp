/**
 * FastMCP HTTP server configuration
 * Loaded from environment variables
 */
export interface FastMCPConfig {
  port: number;
  host: string;
  apiKey: string;
  workspaceBaseDir: string;
  maxWorkspaceSize: number;
  maxFiles: number;
  rateLimitMax: number;
  rateLimitWindow: number;
  corsOrigin: string;
  allowedOrigins: string[];
}

/**
 * Authentication context stored in session
 * Returned by authenticate() and accessible in tools via context.session
 * Reason: Must extend Record<string, unknown> to satisfy FastMCPSessionAuth constraint
 */
export interface AuthContext extends Record<string, unknown> {
  userId: string;
  workspaceDir: string;
  apiKeyValid: boolean;
  createdAt: Date;
}

/**
 * Workspace quota information
 */
export interface WorkspaceQuota {
  size: number;
  files: number;
  withinQuota: boolean;
}

/**
 * File operation parameters
 */
export interface FileOperation {
  path: string;
  content?: string;
  encoding?: 'utf8' | 'base64';
  pattern?: string;
}

/**
 * Rate limiting tracker entry
 */
export interface RateLimitEntry {
  count: number;
  resetAt: number;
}
