import { promises as fs } from 'fs';
import { join, dirname } from 'path';
import { existsSync } from 'fs';

/**
 * Manages file operations within workspaces
 * Supports both UTF-8 text and Base64 binary files
 */
export class FileManager {
  /**
   * Upload/write file to workspace
   * @param workspaceDir - Base workspace directory
   * @param relativePath - Relative path within workspace
   * @param content - File content (text or base64-encoded)
   * @param encoding - Content encoding (utf8 or base64)
   */
  async uploadFile(
    workspaceDir: string,
    relativePath: string,
    content: string,
    encoding: 'utf8' | 'base64' = 'utf8'
  ): Promise<void> {
    const filePath = join(workspaceDir, relativePath);
    const dir = dirname(filePath);

    // Ensure parent directory exists
    if (!existsSync(dir)) {
      await fs.mkdir(dir, { recursive: true });
    }

    // Write file with appropriate encoding
    if (encoding === 'base64') {
      const buffer = Buffer.from(content, 'base64');
      await fs.writeFile(filePath, buffer);
    } else {
      await fs.writeFile(filePath, content, 'utf8');
    }

    console.error(`[FileManager] Uploaded: ${relativePath} (${encoding})`);
  }

  /**
   * Download/read file from workspace
   * @param workspaceDir - Base workspace directory
   * @param relativePath - Relative path within workspace
   * @param encoding - Desired output encoding (utf8 or base64)
   * @returns File content in specified encoding
   */
  async downloadFile(
    workspaceDir: string,
    relativePath: string,
    encoding: 'utf8' | 'base64' = 'utf8'
  ): Promise<string> {
    const filePath = join(workspaceDir, relativePath);

    if (!existsSync(filePath)) {
      throw new Error(`File not found: ${relativePath}`);
    }

    if (encoding === 'base64') {
      const buffer = await fs.readFile(filePath);
      return buffer.toString('base64');
    } else {
      return await fs.readFile(filePath, 'utf8');
    }
  }

  /**
   * List all files in workspace
   * @param workspaceDir - Base workspace directory
   * @param pattern - Optional filter pattern (substring match)
   * @returns Array of relative file paths
   */
  async listFiles(workspaceDir: string, pattern?: string): Promise<string[]> {
    const files: string[] = [];

    const walk = async (dir: string, baseDir: string): Promise<void> => {
      if (!existsSync(dir)) {
        return;
      }

      const entries = await fs.readdir(dir, { withFileTypes: true });

      for (const entry of entries) {
        const fullPath = join(dir, entry.name);
        const relativePath = fullPath.substring(baseDir.length + 1);

        if (entry.isDirectory()) {
          await walk(fullPath, baseDir);
        } else {
          // Filter by pattern if provided
          if (!pattern || relativePath.includes(pattern)) {
            files.push(relativePath);
          }
        }
      }
    };

    await walk(workspaceDir, workspaceDir);
    return files.sort();
  }

  /**
   * Delete file from workspace
   * @param workspaceDir - Base workspace directory
   * @param relativePath - Relative path within workspace
   */
  async deleteFile(workspaceDir: string, relativePath: string): Promise<void> {
    const filePath = join(workspaceDir, relativePath);

    if (!existsSync(filePath)) {
      throw new Error(`File not found: ${relativePath}`);
    }

    await fs.unlink(filePath);
    console.error(`[FileManager] Deleted: ${relativePath}`);
  }

  /**
   * Check if file exists
   * @param workspaceDir - Base workspace directory
   * @param relativePath - Relative path within workspace
   * @returns true if file exists
   */
  fileExists(workspaceDir: string, relativePath: string): boolean {
    const filePath = join(workspaceDir, relativePath);
    return existsSync(filePath);
  }

  /**
   * Get file stats
   * @param workspaceDir - Base workspace directory
   * @param relativePath - Relative path within workspace
   * @returns File stats or null if not found
   */
  async getFileStats(
    workspaceDir: string,
    relativePath: string
  ): Promise<{ size: number; mtime: Date } | null> {
    const filePath = join(workspaceDir, relativePath);

    if (!existsSync(filePath)) {
      return null;
    }

    const stats = await fs.stat(filePath);
    return {
      size: stats.size,
      mtime: stats.mtime,
    };
  }
}
