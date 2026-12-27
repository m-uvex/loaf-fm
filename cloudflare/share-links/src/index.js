// Entry point. Kept apart from links.js so that file loads in plain Node.
import { DurableObject } from "cloudflare:workers";
import { handle, LinkRecord } from "./links.js";

// One object per code. Reads are strongly consistent, so a link works the
// moment it is made and is gone the moment it is deleted; KV can lag a minute
// either way and allows 1,000 writes a day on the free plan.
export class ShareLink extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.record = new LinkRecord(ctx.storage);
  }
  create(target, tokenHash, ttl) {
    return this.record.create(target, tokenHash, ttl);
  }
  update(tokenHash, ttl, target) {
    return this.record.update(tokenHash, ttl, target);
  }
  remove(tokenHash) {
    return this.record.remove(tokenHash);
  }
  lookup() {
    return this.record.lookup();
  }
  alarm() {
    return this.record.expire();
  }
}

export default {
  fetch: (request, env) => handle(request, env),
};
