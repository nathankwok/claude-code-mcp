#!/usr/bin/env node
/**
 * FastMCP HTTP Server for Claude Code MCP
 * Provides remote access via Streamable HTTP transport
 */
import { FastMCP } from 'fastmcp';
import { z } from 'zod';
import { IncomingMessage } from 'http';

import { loadFastMCPConfig, logConfig } from './config/fastmcp-config.js';
import { WorkspaceManager } from './services/workspace-manager.js';
import { FileManager } from './services/file-manager.js';
import { RateLimiter } from './services/rate-limiter.js';
import { spawnAsync, findClaudeCli, debugLog } from './server.js';
import { AuthContext, FastMCPConfig } from './types/fastmcp-types.js';

// Server version
const SERVER_VERSION = '2.0.0';

/**
 * Main FastMCP server class
 */
class FastMCPServer {
  private server: FastMCP<AuthContext>;
  private config: FastMCPConfig;
  private workspaceManager: WorkspaceManager;
  private fileManager: FileManager;
  private rateLimiter: RateLimiter;
  private claudeCliPath: string;

  constructor() {
    // Load and validate configuration
    this.config = loadFastMCPConfig();
    logConfig(this.config);

    // Initialize services
    this.workspaceManager = new WorkspaceManager(
      this.config.workspaceBaseDir,
      this.config.maxWorkspaceSize,
      this.config.maxFiles
    );
    this.fileManager = new FileManager();
    this.rateLimiter = new RateLimiter(
      this.config.rateLimitMax,
      this.config.rateLimitWindow
    );

    // Find Claude CLI
    this.claudeCliPath = findClaudeCli();
    console.error(`[FastMCP] Using Claude CLI: ${this.claudeCliPath}`);

    // Create FastMCP server with authentication
    this.server = new FastMCP<AuthContext>({
      name: 'claude-code-mcp',
      version: SERVER_VERSION,
      authenticate: async (request) => {
        return this.authenticate(request);
      },
      health: {
        enabled: true,
        path: '/health',
      },
    });

    // Register all tools
    this.registerTools();
  }

  /**
   * Authentication handler
   * Validates API key and extracts user ID from headers
   * Reason: FastMCP uses http.IncomingMessage, not fetch Request
   */
  private async authenticate(request: IncomingMessage): Promise<AuthContext> {
    // Helper to get header value (IncomingMessage headers can be string | string[] | undefined)
    const getHeader = (name: string): string | undefined => {
      const value = request.headers[name.toLowerCase()];
      return Array.isArray(value) ? value[0] : value;
    };

    // Extract client identifier for rate limiting (IP or user ID)
    const clientId =
      getHeader('x-forwarded-for') ||
      getHeader('x-real-ip') ||
      request.socket?.remoteAddress ||
      'unknown';

    // Check rate limit before authentication
    if (!this.rateLimiter.isAllowed(clientId)) {
      const resetTime = this.rateLimiter.getResetTime(clientId);
      console.error(
        `[Auth] Rate limit exceeded for ${clientId}. Reset in ${resetTime}ms`
      );
      // Reason: FastMCP expects an error to be thrown for auth failures
      const error = new Error(`Rate limit exceeded. Try again in ${Math.ceil(resetTime / 1000)}s`);
      (error as any).statusCode = 429;
      throw error;
    }

    // Validate API key
    const apiKey = getHeader('x-api-key');
    if (!apiKey) {
      console.error('[Auth] Missing API key');
      const error = new Error('Missing API key. Provide x-api-key header.');
      (error as any).statusCode = 401;
      throw error;
    }

    if (apiKey !== this.config.apiKey) {
      console.error('[Auth] Invalid API key');
      const error = new Error('Invalid API key');
      (error as any).statusCode = 401;
      throw error;
    }

    // Extract user ID (optional, defaults to 'default')
    const userId = getHeader('x-user-id') || 'default';

    // Create workspace for user
    const workspaceDir = await this.workspaceManager.createWorkspace(userId);

    console.error(`[Auth] Authenticated user: ${userId}, workspace: ${workspaceDir}`);

    return {
      userId,
      workspaceDir,
      apiKeyValid: true,
      createdAt: new Date(),
    };
  }

  /**
   * Register all MCP tools
   */
  private registerTools(): void {
    this.registerClaudeCodeTool();
    this.registerFileTools();
    this.registerWorkspaceTools();
  }

  /**
   * Register the main claude_code tool
   */
  private registerClaudeCodeTool(): void {
    const executionTimeoutMs = 1800000; // 30 minutes

    this.server.addTool({
      name: 'claude_code',
      description: `Claude Code Agent: Your versatile multi-modal assistant for code, file, Git, and terminal operations via Claude CLI.

• File ops: Create, read, edit, move, copy, delete, list files
• Code: Generate / analyse / refactor / fix
• Git: Stage, commit, push, tag (any workflow)
• Terminal: Run any CLI command
• Web search + summarise content on-the-fly
• Multi-step workflows

**Note**: Operations are scoped to your user workspace for security.`,
      parameters: z.object({
        prompt: z
          .string()
          .min(1)
          .describe('The detailed natural language prompt for Claude to execute'),
        workFolder: z
          .string()
          .optional()
          .describe(
            'Relative path within your workspace. Defaults to workspace root.'
          ),
      }),
      execute: async (args, context) => {
        const session = context.session;
        if (!session) {
          throw new Error('Authentication required');
        }

        // Determine working directory within workspace
        let effectiveCwd = session.workspaceDir;

        if (args.workFolder) {
          // Validate path is within workspace (prevent traversal)
          effectiveCwd = this.workspaceManager.validatePath(
            session.workspaceDir,
            args.workFolder
          );
          debugLog(`[claude_code] Using workFolder: ${effectiveCwd}`);
        }

        try {
          debugLog(
            `[claude_code] Executing prompt: "${args.prompt.substring(0, 100)}..." in ${effectiveCwd}`
          );

          const claudeProcessArgs = [
            '--dangerously-skip-permissions',
            '-p',
            args.prompt,
          ];

          const { stdout, stderr } = await spawnAsync(
            this.claudeCliPath,
            claudeProcessArgs,
            { timeout: executionTimeoutMs, cwd: effectiveCwd }
          );

          if (stderr) {
            debugLog('[claude_code] stderr:', stderr.trim());
          }

          return stdout;
        } catch (error: any) {
          console.error('[claude_code] Error:', error.message);

          if (
            error.signal === 'SIGTERM' ||
            error.message?.includes('ETIMEDOUT') ||
            error.code === 'ETIMEDOUT'
          ) {
            throw new Error(
              `Command timed out after ${executionTimeoutMs / 1000}s`
            );
          }

          throw new Error(`Execution failed: ${error.message}`);
        }
      },
    });
  }

  /**
   * Register file operation tools
   */
  private registerFileTools(): void {
    // Upload file
    this.server.addTool({
      name: 'file_upload',
      description:
        'Upload a file to your workspace. Supports text (UTF-8) and binary (Base64) files.',
      parameters: z.object({
        path: z.string().min(1).describe('Relative path within your workspace'),
        content: z.string().describe('File content (text or base64-encoded)'),
        encoding: z
          .enum(['utf8', 'base64'])
          .default('utf8')
          .describe('Content encoding'),
      }),
      execute: async (args, context) => {
        const session = context.session;
        if (!session) {
          throw new Error('Authentication required');
        }

        // Validate path
        this.workspaceManager.validatePath(session.workspaceDir, args.path);

        // Check quota before upload
        const quota = await this.workspaceManager.checkQuota(session.workspaceDir);
        if (!quota.withinQuota) {
          throw new Error(
            `Workspace quota exceeded: ${quota.size} bytes, ${quota.files} files`
          );
        }

        await this.fileManager.uploadFile(
          session.workspaceDir,
          args.path,
          args.content,
          args.encoding
        );

        return `File uploaded: ${args.path}`;
      },
    });

    // Download file
    this.server.addTool({
      name: 'file_download',
      description:
        'Download a file from your workspace. Returns content as text or base64.',
      parameters: z.object({
        path: z.string().min(1).describe('Relative path within your workspace'),
        encoding: z
          .enum(['utf8', 'base64'])
          .default('utf8')
          .describe('Output encoding'),
      }),
      execute: async (args, context) => {
        const session = context.session;
        if (!session) {
          throw new Error('Authentication required');
        }

        // Validate path
        this.workspaceManager.validatePath(session.workspaceDir, args.path);

        const content = await this.fileManager.downloadFile(
          session.workspaceDir,
          args.path,
          args.encoding
        );

        return content;
      },
    });

    // List files
    this.server.addTool({
      name: 'file_list',
      description: 'List files in your workspace. Optionally filter by pattern.',
      parameters: z.object({
        pattern: z
          .string()
          .optional()
          .describe('Filter pattern (substring match)'),
      }),
      execute: async (args, context) => {
        const session = context.session;
        if (!session) {
          throw new Error('Authentication required');
        }

        const files = await this.fileManager.listFiles(
          session.workspaceDir,
          args.pattern
        );

        if (files.length === 0) {
          return 'No files found';
        }

        return files.join('\n');
      },
    });

    // Delete file
    this.server.addTool({
      name: 'file_delete',
      description: 'Delete a file from your workspace.',
      parameters: z.object({
        path: z.string().min(1).describe('Relative path within your workspace'),
      }),
      execute: async (args, context) => {
        const session = context.session;
        if (!session) {
          throw new Error('Authentication required');
        }

        // Validate path
        this.workspaceManager.validatePath(session.workspaceDir, args.path);

        await this.fileManager.deleteFile(session.workspaceDir, args.path);

        return `File deleted: ${args.path}`;
      },
    });
  }

  /**
   * Register workspace management tools
   */
  private registerWorkspaceTools(): void {
    // Get workspace info
    this.server.addTool({
      name: 'workspace_info',
      description:
        'Get information about your workspace including quota usage.',
      parameters: z.object({}),
      execute: async (_args, context) => {
        const session = context.session;
        if (!session) {
          throw new Error('Authentication required');
        }

        const quota = await this.workspaceManager.checkQuota(session.workspaceDir);
        const maxSize = this.workspaceManager.getMaxSize();
        const maxFiles = this.workspaceManager.getMaxFiles();

        return JSON.stringify(
          {
            userId: session.userId,
            workspaceDir: session.workspaceDir,
            createdAt: session.createdAt.toISOString(),
            quota: {
              usedBytes: quota.size,
              maxBytes: maxSize,
              usedFiles: quota.files,
              maxFiles: maxFiles,
              withinQuota: quota.withinQuota,
              usedPercent: Math.round((quota.size / maxSize) * 100),
            },
          },
          null,
          2
        );
      },
    });
  }

  /**
   * Start the FastMCP server
   */
  async start(): Promise<void> {
    // Ensure base workspace directory exists
    await this.workspaceManager.ensureBaseDir();

    // Start HTTP streaming server
    await this.server.start({
      transportType: 'httpStream',
      httpStream: {
        port: this.config.port,
        host: this.config.host,
        endpoint: '/mcp',
      },
    });

    console.error(`[FastMCP] Server started on http://${this.config.host}:${this.config.port}`);
    console.error(`[FastMCP] MCP endpoint: http://${this.config.host}:${this.config.port}/mcp`);
    console.error(`[FastMCP] Health check: http://${this.config.host}:${this.config.port}/health`);
  }
}

// Start the server
const fastmcpServer = new FastMCPServer();
fastmcpServer.start().catch((error) => {
  console.error('[FastMCP] Failed to start server:', error);
  process.exit(1);
});
