// Block someone (ui-reference §5.20). The effect works both ways; Settings can undo it.
import { t } from '../core/i18n.js';
import { errorMessage } from '../core/refusals.js';
import { block } from '../api/blocks.js';
import { openDialog } from './dialog.js';

/** openBlockDialog({userId, name, context: 'job'|'chat'|'feed'}) -> Promise<boolean> */
export function openBlockDialog({ userId, name, context = 'job' }) {
  return openDialog({
    title: t('block.title', { name }),
    body: t(context === 'feed' ? 'block.body.feed' : context === 'chat' ? 'block.body.chat' : 'block.body.job'),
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
