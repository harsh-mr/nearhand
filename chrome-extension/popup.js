const tokenInput = document.getElementById('token');
const captureBtn = document.getElementById('capture');
const statusEl = document.getElementById('status');

chrome.storage.local.get(['nearhandToken'], (res) => {
  if (res.nearhandToken) tokenInput.value = res.nearhandToken;
});

tokenInput.addEventListener('change', () => {
  chrome.storage.local.set({ nearhandToken: tokenInput.value.trim() });
});

captureBtn.addEventListener('click', async () => {
  const token = tokenInput.value.trim();
  if (!token) {
    statusEl.textContent = 'Paste your token from Nearhand -> Sources & Privacy first.';
    return;
  }
  chrome.storage.local.set({ nearhandToken: token });
  statusEl.textContent = 'Reading current tab locally...';

  try {
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    if (!tab || !tab.id) {
      statusEl.textContent = 'No active tab found.';
      return;
    }

    const [{ result }] = await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      func: () => ({
        url: location.href,
        title: document.title,
        text: (document.body ? document.body.innerText : '').slice(0, 16000),
      }),
    });

    const resp = await fetch('http://127.0.0.1:47821/v1/capture', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'X-Nearhand-Token': token,
      },
      body: JSON.stringify(result),
    });

    const data = await resp.json();
    if (!resp.ok) {
      statusEl.textContent = `Error: ${data.error || resp.status}`;
      return;
    }
    statusEl.textContent = `Saved locally (${data.indexed} item(s) extracted).`;
  } catch (err) {
    statusEl.textContent = 'Could not reach Nearhand on 127.0.0.1:47821. Enable Local Bridge in Nearhand.';
  }
});
