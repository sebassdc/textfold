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

  let mobileUnit = null, reportedUnit = null, inLaptopNotes = false;
  function mobileSource(uid) {
    if (uid && U[uid]) mobileUnit = uid;
    const current = mobileUnit || bookmarkPosition()?.unitID;
    if (!current || current === reportedUnit) return;
    reportedUnit = current;
    window.textfoldSend('sourceUnit', current).catch(() => {});
  }
  function mobileSelection(anchors) {
    const anchor = anchors.find(a => a.unit && U[a.unit]);
    if (!anchor) return;
    mobileSource(anchor.unit);
    const button = h('button', 'textfold-passage', 'Passage Actions');
    button.type = 'button';
    button.addEventListener('click', () => {
      hideSelbar();
      getSelection().removeAllRanges();
      window.textfoldSend('passage', anchor.unit).catch(() => {});
    });
    selbar.append(button);
  }
  window.__textfoldMobile.passage = () => {
    const selected = selectionAnchors()?.find(a => a.unit && U[a.unit]);
    const uid = selected?.unit || mobileUnit || bookmarkPosition()?.unitID;
    if (!uid) return;
    mobileSource(uid);
    window.textfoldSend('passage', uid).catch(() => {});
  };
  window.__textfoldMobile.ask = () => {
    const anchor = selectionAnchors()?.find(a => a.unit && U[a.unit]);
    const uid = anchor?.unit || mobileUnit || bookmarkPosition()?.unitID;
    if (!uid) return;
    const unit = U[uid], range = unit.sents[0];
    const target = anchor || {
      unit: uid, section: chunkOf[uid]?.id, level, lang: BASE,
      quote: { exact: range ? toksText(unit.toks, range[0], range[1] - 1) : '' }
    };
    hideSelbar();
    getSelection().removeAllRanges();
    openNote({ id: noteId(), kind: 'ask', anchor: target, text: '', thread: [] }, true);
  };
  docEl.addEventListener('click', event => {
    const unit = event.target.closest('.u[data-u]');
    if (unit) mobileSource(unit.dataset.u);
  });
  let sourceFrame = 0;
  addEventListener('scroll', () => {
    if (sourceFrame) return;
    sourceFrame = requestAnimationFrame(() => {
      sourceFrame = 0;
      if (!busy && !stage && !mobileUnit) mobileSource(null);
    });
  }, { passive: true });
  requestAnimationFrame(() => mobileSource(null));

  window.__textfoldMobile.updateContent = async (id, unit, language, name) => {
    const el = unitEl.get(id);
    if (!el || !U[id]) throw new Error('Open the passage again to display the saved result.');
    if (stage) snapNow();
    const deadline = performance.now() + 3000;
    while (busy && performance.now() < deadline) await new Promise(requestAnimationFrame);
    if (busy) throw new Error('The result was saved. Reopen the document to display it.');
    U[id] = unit;
    if (language && language !== BASE) {
      if (name) NAMES[language] = name;
      addTranslation(language, { units: { [id]: unit.tr[language] } });
      setLang(language);
    } else {
      if (lang !== BASE) setLang(BASE);
      renderUnit(id, true);
      capEpoch++;
      mapKey = '';
      if (level === 0) renderTview();
      if (mapShown) mapRender();
      relayout();
      warmSoon();
      if (level !== 2 || busy) setLevel(2, { el, y: Math.max(86, el.getBoundingClientRect().top), frac: 0 });
    }
    mobileSource(id);
  };

  function mobileEditNote(note) {
    if (note.anchor.unit) mobileSource(note.anchor.unit);
    if (!inLaptopNotes || note.kind === 'ask') return false;
    closeNote();
    window.textfoldSend('editNote', { id: note.id, text: note.text || '', quote: passage(note.anchor) }).catch(() => {});
    return true;
  }
  window.__textfoldMobile.laptopNotes = enabled => {
    inLaptopNotes = enabled;
    if (enabled && popNote && popNote.kind !== 'ask') {
      flushMobile();
      mobileEditNote(popNote);
    }
  };
  window.__textfoldMobile.editNote = async (id, text) => {
    const note = notes.find(item => item.id === id);
    if (!note) throw new Error('This note has been deleted.');
    await saveNote({ ...note, text });
    await window.textfoldSave(NOTES_KEY, JSON.stringify(notes));
  };

  async function mobileAsk(note, question, history, language, request) {
    await window.textfoldSave(NOTES_KEY, JSON.stringify(notes));
    if (request.ctl.signal.aborted) throw new Error("Canceled.");
    const reply = await window.textfoldSend('ask', {
      request: request.req, anchor: note.anchor, question,
      history: history.map(({q, a}) => ({ question: q, answer: a }))
    });
    return { ...note, thread: [...history, { ...reply, q: question, lang: language }] };
  }
  function mobileCitations(turn) {
    if (!turn.sourceQuotes?.length) return '';
    return '<ul class="textfold-source-quotes">' +
      turn.sourceQuotes.map(quote => '<li>' + esc(quote) + '</li>').join('') + '</ul>';
  }
