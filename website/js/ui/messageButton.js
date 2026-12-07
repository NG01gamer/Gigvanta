// "Message" on a profile and "Message employer" on a job page: both start (or
// reopen) a chat through openConversation, which asks contact_check first, and
// say why when a chat may not start.
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href, navigate } from '../core/router.js';
import { errorMessage } from '../core/refusals.js';
import { toast } from './toast.js';

/** Opens the chat with otherId (about jobId) or shows the refusal. Returns true when it opened. */
export async function startChat(otherId, jobId = null) {
  try {
    const m = await import('../api/messages.js');
    const r = await m.openConversation(otherId, jobId);
    if (r && r.conversationId) {
      navigate(href('messages', { id: r.conversationId }));
      return true;
    }
    toast(t((r && r.refusalKey) || 'error.conversation'), 'danger');
  } catch (err) {
    const m = errorMessage(err, 'conversation');
    toast(t(m.key, m.params), 'danger');
  }
  return false;
}

/** messageButton({otherId, jobId?, label}) -> <button> that is busy while the chat opens. */
export function messageButton({ otherId, jobId = null, label, className = 'btn' }) {
  const b = el('button', { class: className, attrs: { type: 'button' } }, label);
  b.addEventListener('click', async () => {
    if (b.getAttribute('aria-disabled') === 'true') return;
    b.setAttribute('aria-disabled', 'true');
    const opened = await startChat(otherId, jobId);
    b.removeAttribute('aria-disabled');
    if (!opened && b.isConnected) b.focus();
  });
  return b;
}
