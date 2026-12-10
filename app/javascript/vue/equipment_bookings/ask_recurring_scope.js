import { h, render } from 'vue';
import RecurringScopeModal from './recurring_scope_modal.vue';

// Asks which occurrences of a recurring event an edit or delete applies to.
// Resolves with 'this', 'following' or 'all', or null when the user cancels.
// The modal is mounted on <body> with the caller's app context, so it stacks above other open modals.
export default function askRecurringScope(component, mode) {
  return new Promise((resolve) => {
    const container = document.createElement('div');
    let settled = false;

    const settle = (scope) => {
      if (settled) return;
      settled = true;
      resolve(scope);
      render(null, container);
      container.remove();
    };

    const vnode = h(RecurringScopeModal, { mode, onConfirm: settle, onClose: () => settle(null) });
    vnode.appContext = component.$.appContext;
    document.body.appendChild(container);
    render(vnode, container);
  });
}
