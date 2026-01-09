import { promises as fs } from 'fs';
import { join, resolve } from 'path';
import { existsSync } from 'fs';
import { WorkspaceQuota } from '../types/fastmcp-types.js';

/**
 * Manages workspace directories for users
 * Enforces quotas and prevents path traversal attacks
 */
export class WorkspaceManager {
  private baseDir: string;
  private maxSize: number;
  private maxFiles: number;

  constructor(baseDir: string, maxSize: number, maxFiles: number) {
    this.baseDir = baseDir;
    this.maxSize = maxSize;
    this.maxFiles = maxFiles;
  }

  /**
   * Create workspace directory for user
   * @param userId - User identifier (will be sanitized)
   * @returns Absolute path to workspace
   */
  async createWorkspace(userId: string): Promise<string> {
    // Sanitize userId to prevent directory injection
    const sanitizedUserId = userId.replace(/[^a-zA-Z0-9_-]/g, '_');
    const workspaceDir = join(this.baseDir, sanitizedUserId);

    if (!existsSync(workspaceDir)) {
      console.error(`[WorkspaceManager] Creating workspace: ${workspaceDir}`);
      await fs.mkdir(workspaceDir, { recursive: true });
    } else {
      console.error(`[WorkspaceManager] Workspace exists: ${workspaceDir}`);
    }

    return workspaceDir;
  }

  /**
   * Validate path is within workspace (prevent path traversal)
   * @param workspaceDir - Base workspace directory
   * @param relativePath - User-provided relative path
   * @returns Absolute path if valid
   * @throws Error if path escapes workspace
   */
  validatePath(workspaceDir: string, relativePath: string): string {
    // Resolve the absolute path
    const absolutePath = resolve(workspaceDir, relativePath);

    // Ensure the resolved path is still within the workspace
    // Reason: Prevents ../../../etc/passwd style attacks
    if (!absolutePath.startsWith(resolve(workspaceDir))) {
      throw new Error(
        `Path traversal detected: "${relativePath}" escapes workspace`
      );
    }

    return absolutePath;
  }

  /**
   * Check workspace quota (size and file count)
   * @param workspaceDir - Workspace directory to check
   * @returns Quota information with current usage
   */
  async checkQuota(workspaceDir: string): Promise<WorkspaceQuota> {
    let totalSize = 0;
    let fileCount = 0;

    const walk = async (dir: string): Promise<void> => {
      if (!existsSync(dir)) {
        return;
      }

      const entries = await fs.readdir(dir, { withFileTypes: true });

      for (const entry of entries) {
        const fullPath = join(dir, entry.name);

        if (entry.isDirectory()) {
          await walk(fullPath);
        } else {
          try {
            const stats = await fs.stat(fullPath);
            totalSize += stats.size;
            fileCount++;
          } catch (err) {
            // File may have been deleted during walk
            console.warn(`[WorkspaceManager] Error stating file ${fullPath}: ${err}`);
          }
        }
      }
    };

    await walk(workspaceDir);

    const withinQuota = totalSize <= this.maxSize && fileCount <= this.maxFiles;

    return {
      size: totalSize,
      files: fileCount,
      withinQuota,
    };
  }

  /**
   * Delete workspace directory and all contents
   * @param workspaceDir - Directory to delete
   */
  async deleteWorkspace(workspaceDir: string): Promise<void> {
    if (existsSync(workspaceDir)) {
      console.error(`[WorkspaceManager] Deleting workspace: ${workspaceDir}`);
      await fs.rm(workspaceDir, { recursive: true, force: true });
    }
  }

  /**
   * Ensure base directory exists
   */
  async ensureBaseDir(): Promise<void> {
    if (!existsSync(this.baseDir)) {
      console.error(`[WorkspaceManager] Creating base directory: ${this.baseDir}`);
      await fs.mkdir(this.baseDir, { recursive: true });
    }
  }

  /**
   * Get configured max workspace size in bytes
   */
  getMaxSize(): number {
    return this.maxSize;
  }

  /**
   * Get configured max file count
   */
  getMaxFiles(): number {
    return this.maxFiles;
  }

  /**
   * Get base directory path
   */
  getBaseDir(): string {
    return this.baseDir;
  }
}
