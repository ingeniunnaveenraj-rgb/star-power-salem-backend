const parameters = new URLSearchParams(location.hash.slice(1));
const invite = parameters.get('invite_token');
const recovery = parameters.get('recovery_token');

if (invite || recovery) {
  history.replaceState(null, '', location.pathname + location.search);
  const modal = document.querySelector('#identity-setup');
  const form = document.querySelector('#identity-form');
  const input = document.querySelector('#new-password');
  const message = document.querySelector('#identity-message');
  const submit = document.querySelector('#identity-submit');
  document.querySelector('#identity-close').addEventListener('click', () => modal.close());
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (submit.disabled) return;
    submit.disabled = true;
    message.textContent = 'Saving your password…';
    try {
      const response = await fetch('/api/identity/setup', {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, redirect: 'error',
        body: JSON.stringify({ type: invite ? 'invite' : 'recovery', token: invite || recovery, password: input.value }),
      });
      if (!response.ok) {
        const result = await response.json();
        message.textContent = result.error || 'The request could not be completed.';
        submit.disabled = false;
        return;
      }
      input.value = '';
      input.disabled = true;
      message.textContent = 'Password saved. You can now sign in to the Android app.';
    } catch {
      message.textContent = 'Could not reach the account service. Try again.';
      submit.disabled = false;
    }
  });
  modal.showModal();
}
