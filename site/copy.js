/* Copy buttons for code blocks. */
(() => {
  'use strict';
  for (const button of document.querySelectorAll('[data-copy]')) {
    let timer;
    button.addEventListener('click', async () => {
      const code = document.getElementById(button.dataset.copy);
      let label = 'Copied';
      try {
        await navigator.clipboard.writeText(code.textContent);
      } catch {
        getSelection().selectAllChildren(code);
        label = 'Selected';
      }
      button.textContent = label;
      clearTimeout(timer);
      timer = setTimeout(() => { button.textContent = 'Copy'; }, 1800);
    });
  }
})();
