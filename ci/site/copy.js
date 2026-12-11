// Adds a Copy button to each install command (.cmd). Without JS the commands stay selectable.
for (const box of document.querySelectorAll('.cmd')) {
  const pre = box.querySelector('pre');
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.textContent = 'Copy';
  btn.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(pre.textContent);
      btn.textContent = 'Copied';
    } catch (e) {
      btn.textContent = 'Select and copy';
    }
    setTimeout(() => { btn.textContent = 'Copy'; }, 2000);
  });
  box.appendChild(btn);
}
