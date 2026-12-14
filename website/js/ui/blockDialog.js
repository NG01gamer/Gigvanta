// Block someone (ui-reference §5.20). The effect works both ways; Settings can undo it.
// The help line says where to get help at once (ui/helpLine.js).
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { errorMessage } from '../core/refusals.js';
import { block } from '../api/blocks.js';
import { openDialog } from './dialog.js';
import { helpLine } from './helpLine.js';

/** openBlockDialog({userId, name, context: 'job'|'chat'|'feed'}) -> Promise<boolean> */
export function openBlockDialog({ userId, name, context = 'job' }) {
  return openDialog({
    title: t('block.title', { name }),
    body: el('div', { class: 'stack' },
      el('p', {}, t(context === 'feed' ? 'block.body.feed' : context === 'chat' ? 'block.body.chat' : 'block.body.job')),
      helpLine()),
    confirmLabel: t('block.confirm'),
    danger: true,
    onConfirm: async () => {
      try {
        await block(userId);
        return null;
      } catch (err) {
        const m = errorMessage(err, 'generic');
        return t(m.key, m.params);
      }
    },
  });
}
