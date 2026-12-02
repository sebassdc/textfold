(() => {
  const send = (action, value) => window.webkit.messageHandlers.textfold.postMessage({ action, value });
  Object.defineProperty(window, 'textfoldSend', { value: send });
  const values = new Map(Object.entries(initialValues));
  const writes = new Map();
  function save(key, value) {
    if (values.get(key) === value && writes.has(key)) return writes.get(key);
    values.set(key, value);
    const write = send('storage', { key, value }).catch(error => {
      if (writes.get(key) === write) writes.delete(key);
      showError(error);
      throw error;
    });
    writes.set(key, write);
    return write;
  }
  Object.defineProperty(window, 'textfoldSave', { value: save });
  const local = {
    get length() { return values.size; },
    key(index) { return [...values.keys()][index] ?? null; },
    getItem(key) { return values.get(String(key)) ?? null; },
    setItem(key, value) {
      key = String(key); value = String(value);
      save(key, value).catch(() => {});
    },
    removeItem(key) {
      values.delete(String(key));
      writes.delete(String(key));
      send('storage', { key: String(key), value: null }).catch(error => showError(error));
    }
  };
  function showError(error) {
    const status = document.createElement('p');
    status.setAttribute('role', 'alert');
    status.textContent = 'TextFold could not save: ' + error.message;
    status.style.cssText = 'position:fixed;bottom:64px;left:12px;right:12px;z-index:2000;padding:14px;background:Canvas;color:CanvasText;border:1px solid currentColor';
    document.body.append(status);
    setTimeout(() => status.remove(), 7000);
  }
  Object.defineProperty(window, 'localStorage', { configurable: false, value: local });
  Object.defineProperty(window, 'desktop', {
    value: Object.freeze({
      async saveFile(name, value) {
        if (value instanceof ArrayBuffer) {
          const bytes = new Uint8Array(value);
          let binary = '';
          for (let i = 0; i < bytes.length; i += 16_384) {
            binary += String.fromCharCode(...bytes.subarray(i, i + 16_384));
          }
          return send('export', { name, base64: btoa(binary) });
        }
        return send('export', { name, text: value });
      }
    })
  });
  window.print = () => send('print', null).catch(error => showError(error)).finally(() => {
    window.dispatchEvent(new Event('afterprint'));
  });
})();
