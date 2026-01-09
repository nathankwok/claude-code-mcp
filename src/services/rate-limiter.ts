import { RateLimitEntry } from '../types/fastmcp-types.js';

/**
 * Simple in-memory rate limiter
 * Tracks requests per IP address within a sliding window
 */
export class RateLimiter {
  private limits: Map<string, RateLimitEntry> = new Map();
  private maxRequests: number;
  private windowMs: number;

  constructor(maxRequests: number, windowMs: number) {
    this.maxRequests = maxRequests;
    this.windowMs = windowMs;

    // Cleanup expired entries every minute
    setInterval(() => this.cleanup(), 60000);
  }

  /**
   * Check if a request should be allowed
   * @param identifier - Usually IP address or user ID
   * @returns true if request is allowed, false if rate limited
   */
  isAllowed(identifier: string): boolean {
    const now = Date.now();
    const entry = this.limits.get(identifier);

    if (!entry) {
      // First request from this identifier
      this.limits.set(identifier, {
        count: 1,
        resetAt: now + this.windowMs,
      });
      return true;
    }

    if (now >= entry.resetAt) {
      // Window has expired, reset counter
      this.limits.set(identifier, {
        count: 1,
        resetAt: now + this.windowMs,
      });
      return true;
    }

    if (entry.count >= this.maxRequests) {
      // Rate limit exceeded
      return false;
    }

    // Increment counter
    entry.count++;
    return true;
  }

  /**
   * Get remaining requests for an identifier
   * @param identifier - Usually IP address or user ID
   * @returns Number of remaining requests in current window
   */
  getRemaining(identifier: string): number {
    const entry = this.limits.get(identifier);
    if (!entry || Date.now() >= entry.resetAt) {
      return this.maxRequests;
    }
    return Math.max(0, this.maxRequests - entry.count);
  }

  /**
   * Get time until rate limit resets
   * @param identifier - Usually IP address or user ID
   * @returns Milliseconds until reset, or 0 if not rate limited
   */
  getResetTime(identifier: string): number {
    const entry = this.limits.get(identifier);
    if (!entry) {
      return 0;
    }
    const remaining = entry.resetAt - Date.now();
    return Math.max(0, remaining);
  }

  /**
   * Remove expired entries to prevent memory leaks
   */
  private cleanup(): void {
    const now = Date.now();
    let cleaned = 0;

    for (const [key, entry] of this.limits.entries()) {
      if (now >= entry.resetAt) {
        this.limits.delete(key);
        cleaned++;
      }
    }

    if (cleaned > 0) {
      console.error(`[RateLimiter] Cleaned up ${cleaned} expired entries`);
    }
  }

  /**
   * Get current number of tracked identifiers
   * Useful for monitoring
   */
  getTrackedCount(): number {
    return this.limits.size;
  }

  /**
   * Clear all rate limit entries
   * Useful for testing
   */
  clear(): void {
    this.limits.clear();
  }
}
