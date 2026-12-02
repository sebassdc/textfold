  let savedLanguage = lang;
  const bookmarkPosition = () => {
    const anchor = defaultAnchor(), el = anchor && anchor.el;
    if (!el) return null;
    const uid = el.dataset.u || (el.classList.contains('hd') && IDS[HEAD_IDX.get(el)]);
    return uid && unitEl.has(uid) ? {
      unitID: uid, level, language: lang, offset: Math.round(unitEl.get(uid).getBoundingClientRect().top)
    } : null;
  };
  function flushMobile() {
    const field = npop.querySelector('.np-text');
    if (field && popNote && !popDraft && field.value !== (popNote.text || '')) {
      clearTimeout(saveTimer);
      popNote = { ...popNote, text: field.value };
      saveNote(popNote);
    }
    savePos();
    if (savedLanguage !== lang || !busy) {
      savedLanguage = lang;
      window.textfoldSend('position', bookmarkPosition()).catch(() => {});
    }
  }
  window.__textfoldMobile = {
    find: openFind,
    save: openSave,
    notes: () => { if (nmenu.hidden) nbtn.click(); },
    note: () => {
      showSelbar();
      const selected = selbar.querySelector('[data-act="note"]');
      if (!selbar.hidden && selected) { selected.click(); return; }
      const n = { id: noteId(), kind: 'note', text: '', anchor: { on: 'paper', lang, level, quote: { exact: '' } } };
      saveNote(n);
      openNote(n);
    },
    goBookmark: async (mark) => {
      const el = unitEl.get(mark.unitID);
      if (!el) throw new Error('The bookmarked passage was not found.');
      const finish = () => {
        if (level !== 0) el.scrollIntoView({ block: 'center' });
      };
      if (mark.language && mark.language !== lang) {
        setLang(mark.language);
        const deadline = performance.now() + 2500;
        while (busy && performance.now() < deadline) await new Promise(requestAnimationFrame);
      }
      if (mark.level !== level) {
        setLevel(mark.level, { el, y: Math.max(86, mark.offset), frac: 0 });
        const deadline = performance.now() + 2500;
        while ((busy || stage || level !== mark.level) && performance.now() < deadline) {
          await new Promise(requestAnimationFrame);
        }
      }
      finish();
    },
    openNote: (id) => {
      const note = notes.find(n => n.id === id);
      if (!note) return;
      flyToNote(note);
    },
    current: bookmarkPosition,
    flush: flushMobile,
    focus: () => setFocus(!focusOn)
  };
  if (matchMedia('(pointer: coarse)').matches) {
    let touchSelection = null;
    document.addEventListener('selectionchange', () => {
      clearTimeout(touchSelection);
      if (!getSelection().isCollapsed) touchSelection = setTimeout(showSelbar, 120);
    });
    const chrome = document.createElement('button');
    chrome.type = 'button';
    chrome.className = 'textfold-end-focus';
    chrome.textContent = 'Exit focus';
    chrome.addEventListener('click', () => setFocus(false));
    document.body.append(chrome);
  }
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'hidden') flushMobile();
  });
  addEventListener('pagehide', flushMobile);
