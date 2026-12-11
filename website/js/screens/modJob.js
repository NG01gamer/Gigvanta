// Edit as moderator (#/moderate-job/<id>, admins only): the Post a job form,
// prefilled with someone else's job and saved with rpc/admin_update_job
// (screens/postJob.js, admin mode).
import { renderForm } from './postJob.js';

export function render(ctx) {
  return renderForm(ctx, { admin: true });
}
