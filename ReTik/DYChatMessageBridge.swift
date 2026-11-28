import WebKit






enum DYChatMessageMenu {
    static let script = #"""
(() => {
  if (window.__ddMsgMenuHook) return; window.__ddMsgMenuHook = 1;
  const post = o => { try { window.webkit.messageHandlers.ddMsg.postMessage(JSON.stringify(o)); } catch (e) {} };
  let timer = null, start = null, swallowUntil = 0;
  const cancel = () => { if (timer) { clearTimeout(timer); timer = null; } start = null; };
  document.addEventListener('touchstart', ev => {
    cancel();
    if (!ev.touches || ev.touches.length !== 1) return;
    const bubble = ev.target && ev.target.closest ? ev.target.closest('[data-e2e="msg-item-content"]') : null;
    if (!bubble) return;
    const t = ev.touches[0];
    start = { x: t.clientX, y: t.clientY };
    timer = setTimeout(() => {
      timer = null;
      if (!bubble.isConnected) return;
      for (const old of document.querySelectorAll('[data-dd-msg-target]')) old.removeAttribute('data-dd-msg-target');
      const token = Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
      bubble.setAttribute('data-dd-msg-target', token);

      swallowUntil = Date.now() + 700;
      post({ type: 'msg-menu', token: token });
    }, 550);
  }, { capture: true, passive: true });
  document.addEventListener('touchmove', ev => {
    if (!timer || !start || !ev.touches || !ev.touches[0]) return;
    const t = ev.touches[0];
    if (Math.abs(t.clientX - start.x) > 10 || Math.abs(t.clientY - start.y) > 10) cancel();
  }, { capture: true, passive: true });
  for (const name of ['touchend', 'touchcancel']) document.addEventListener(name, cancel, { capture: true, passive: true });
  window.addEventListener('click', ev => {
    if (Date.now() >= swallowUntil) return;
    swallowUntil = 0;
    ev.preventDefault(); ev.stopImmediatePropagation();
  }, true);
})();
"""#
}

extension DYChatWebBridge {
    enum MessageDelete: String {
        case ok
        case gone
        case noDelete = "no-delete"
        case scope
        case unconfirmed


        var failure: String? {
            switch self {
            case .ok: nil
            case .gone: "这条消息已经不在页面上了，请重新长按"
            case .noDelete: "抖音网页版没有给这条消息删除选项"
            case .scope: "账号变了，没有删除"
            case .unconfirmed: "已经点了删除，但没看到消息消失，请回到聊天里核对"
            }
        }
    }


    static func deleteMessage(token: String, web: WKWebView) async -> MessageDelete? {
        guard !token.isEmpty, token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        let raw = try? await web.callAsyncJavaScript(helpersJS + deleteMessageJS, arguments: ["token": token], contentWorld: .page)
        let result = (raw as? String).flatMap(MessageDelete.init(rawValue:))
        DYLiveModel.log("DDSEND chat-message-delete result=\(result?.rawValue ?? "nil")")
        return result
    }

    static let deleteMessageJS = #"""
    const el = document.querySelector('[data-dd-msg-target="' + token + '"]');
    if (!el || !el.isConnected) return 'gone';
    const label = e => (e.textContent || '').trim();

    const leaves = () => [...document.querySelectorAll('div,span,button')]
      .filter(e => e.childElementCount === 0 && label(e) === '删除'
        && !e.closest('[class*="ConversationItemMenu"],[data-e2e="conversation-item"]'));
    const clickable = e => {
      for (let n = e, d = 0; n && d < 4; n = n.parentElement, d++) {
        if (typeof props(n)?.onClick === 'function') return n;
      }
      return null;
    };
    const before = new Set(leaves());
    const scope = window.__ddAccountScope || '';
    try {
      invoke(el, 'onContextMenu');
      let target = null;
      for (let i = 0; i < 20 && !target; i++) {
        await sleep(80);
        for (const leaf of leaves()) {
          if (before.has(leaf)) continue;
          const c = clickable(leaf);
          if (c) { target = c; break; }
        }
      }
      if (!target) return 'no-delete';
      if ((window.__ddAccountScope || '') !== scope) return 'scope';
      if (!el.isConnected) return 'gone';
      invoke(target);
      for (let i = 0; i < 40; i++) {
        await sleep(100);
        if (!el.isConnected) return 'ok';
      }
      return 'unconfirmed';
    } finally {

      try { document.body.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true })); } catch (e) {}
      if (el.isConnected) el.removeAttribute('data-dd-msg-target');
    }
    """#
}





enum DYChatImagePreviewClose {
    static let script = #"""
(() => {
  if (window.__ddPhotoHook) return; window.__ddPhotoHook = 1;
  const post = o => { try { window.webkit.messageHandlers.ddMsg.postMessage(JSON.stringify(o)); } catch (e) {} };
  const orig = img => (img.dataset && img.dataset.ddOrig) || img.currentSrc || img.getAttribute('src') || '';


  const payloadOf = root => {
    const seen = new Set();
    for (let n = root, d = 0; n && d < 12; n = n.parentElement, d++) {
      for (const k of Object.keys(n)) {
        if (k.startsWith('__reactProps')) {
          const m = n[k] && n[k].message;
          if (m) { try { return m.parsedContent || JSON.parse(m.content || 'null'); } catch (_) { return null; } }
        }
        if (!k.startsWith('__reactFiber') && !k.startsWith('__reactInternalInstance')) continue;
        for (let f = n[k], depth = 0; f && depth < 24 && !seen.has(f); f = f.return, depth++) {
          seen.add(f);
          const m = f.memoizedProps && f.memoizedProps.message;
          if (m) { try { return m.parsedContent || JSON.parse(m.content || 'null'); } catch (_) { return null; } }
        }
      }
      if (n.matches && n.matches('[data-e2e="message-item"]')) break;
    }
    return null;
  };

  const bestURL = pl => {
    const r = pl && pl.resource_url;
    if (!r) return null;
    if (typeof r === 'string') return /^https?:/.test(r) ? r : null;
    const order = ['origin_url_list', 'large_url_list', 'url_list', 'medium_url_list', 'thumb_url_list'];
    for (const k of order) { const l = r[k]; if (Array.isArray(l)) { const u = l.find(x => typeof x === 'string' && /^https?:/.test(x)); if (u) return u; } }
    const all = []; const walk = (o, d) => { if (!o || d > 3) return; if (typeof o === 'string') { if (/^https?:/.test(o)) all.push(o); return; } if (typeof o === 'object') Object.values(o).forEach(v => walk(v, d + 1)); };
    walk(r, 0);
    return all[0] || null;
  };
  const fullOf = (img, msg) => {
    const o = orig(img);
    if (/^https?:/.test(o) && !/~tplv-[^/]*(?:resize|thumb)/.test(o)) return o;
    return bestURL(payloadOf(msg)) || o;
  };

  const isPhotoMessage = img => {
    if (!img || img.tagName !== 'IMG') return null;
    if (!/\/chat/.test(location.pathname)) return null;
    const msg = img.closest('[data-e2e="message-item"], [class*="MessageItem"]');
    if (!msg) return null;
    if (img.closest('[class*="MessageItemImage"]')) return img.closest('[data-e2e="message-item"]') || msg;

    const own = String(img.className || '') + ' ' + String((img.parentElement && img.parentElement.className) || '');
    if (/avatar|emoji|sticker|ShareAweme|BulletBulletVideo|videoCard|VideoCard/i.test(own)) return null;
    if (img.closest('[class*="ShareAweme"],[class*="BulletBulletVideo"],[class*="videoCard"],[class*="VideoCard"]')) return null;
    const r = img.getBoundingClientRect();
    if (r.width < 60 || r.height < 60) return null;
    return msg;
  };
  const swallow = e => { e.preventDefault(); e.stopPropagation(); if (e.stopImmediatePropagation) e.stopImmediatePropagation(); };
  let armed = null;

  ['pointerdown', 'mousedown', 'mouseup', 'dblclick'].forEach(t => document.addEventListener(t, e => {
    const img = e.target && e.target.closest ? e.target.closest('img') : null;
    if (isPhotoMessage(img)) { armed = img; swallow(e); }
  }, true));
  document.addEventListener('click', e => {
    const img = e.target && e.target.closest ? e.target.closest('img') : null;
    const msg = isPhotoMessage(img);
    if (!msg) {
      if (img && /\/chat/.test(location.pathname) && img.closest('[data-e2e="message-item"], [class*="MessageItem"]')) {
        post({ type: 'photo-miss', cls: String(img.className || '').slice(0, 80), box: String((img.parentElement && img.parentElement.className) || '').slice(0, 80) });
      }
      armed = null; return;
    }
    swallow(e);
    const imgs = [...msg.querySelectorAll('img')].filter(i => isPhotoMessage(i));
    const list = (imgs.length ? imgs : [img]);
    const urls = list.map(i => fullOf(i, msg)).filter(Boolean);

    const shown = list.map(i => {
      const s = i.getAttribute('src') || '';
      if (s.startsWith('data:image/')) return s;
      try {
        if (!i.naturalWidth) return null;
        const c = document.createElement('canvas');
        c.width = i.naturalWidth; c.height = i.naturalHeight;
        c.getContext('2d').drawImage(i, 0, 0);
        return c.toDataURL('image/jpeg', 0.92);
      } catch (e) { return null; }
    });
    post({ type: 'photo', urls, shown, index: Math.max(0, list.indexOf(img)),
           src: urls.map(u => u.startsWith('data:') ? 'data' : 'net').join(','),
           sizes: list.map(i => (i.naturalWidth || 0) + 'x' + (i.naturalHeight || 0)).join(',') });
    armed = null;
  }, true);

  const esc = () => { const ev = new KeyboardEvent('keydown', { key: 'Escape', code: 'Escape', bubbles: true });
    try { Object.defineProperty(ev, 'keyCode', { get: () => 27 }); Object.defineProperty(ev, 'which', { get: () => 27 }); } catch (e) {} return ev; };
  const shell = el => !!(el.closest && el.closest('.chatDark, .chatLight, [class*="componentsEntrywrapper"]'));
  new MutationObserver(() => {
    const semi = document.querySelector('.semi-image-preview');
    const big = [...document.querySelectorAll('img')].find(i => /scale\(/.test((i.style && i.style.transform) || '') && !shell(i));
    if (semi || big) { window.dispatchEvent(esc()); document.dispatchEvent(esc()); post({ type: 'preview-close', why: 'web-viewer-suppressed' }); }
  }).observe(document.documentElement, { childList: true, subtree: true });
})();
"""#
}
