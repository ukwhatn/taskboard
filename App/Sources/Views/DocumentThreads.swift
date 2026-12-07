import Foundation
import TaskboardKit

/// 文書の本文の中に描くコメントのスレッドと、下の帯のレビューの送信（WKWebView の中の HTML）。
/// スレッドは引用した所を含むブロックの直後に置き（GitHub の行へのコメントと同じ形）、置けないもの（文書全体・別の版・本文に見つからない）は末尾の「そのほかのコメント」にまとめる。
/// 帯は質問の欄（`DocumentForms`）と 1 本を分け合い、こちらはレビューの区画だけを描く
@MainActor
enum DocumentThreads {
    // MARK: 欄に渡す中身

    struct Payload: Encodable {
        var canWrite: Bool
        var blocked: String?
        /// 今描いている版。同じ版のコメントだけを本文の中に置く
        var rev: Int
        var labels: [String: String]
        var comments: [CommentItem]
        var review: ReviewItem
    }

    struct CommentItem: Encodable {
        var id: Int64
        var rev: Int
        var state: String
        var exact: String?
        var prefix: String?
        var body: String
        var meta: String
        var replies: [ReplyItem]
    }

    struct ReplyItem: Encodable {
        var author: String
        var body: String
        var draft: Bool
    }

    struct ReviewItem: Encodable {
        /// 帯にレビューの区画を出す（下書きか総括かレビュー依頼がある）
        var shown: Bool
        var drafts: Int
        var summary: String
        var draftsLabel: String
        var hint: String
    }

    static func payload(comments: [DocComment], rev: Int, review: ReviewDraft?, requested: Bool, canWrite: Bool, blocked: String?) -> Payload {
        let ordered = comments.sorted { $0.createdAt < $1.createdAt }
        let replies = comments.flatMap(\.replies).filter { $0.state == .draft }.count
        let drafts = (review?.comments.count ?? comments.filter { $0.state == .draft }.count) + replies
        let summary = review?.review?.summary ?? ""
        return Payload(
            canWrite: canWrite, blocked: blocked, rev: rev, labels: labels,
            comments: ordered.map { item($0, rev: rev) },
            review: ReviewItem(
                shown: canWrite && (drafts > 0 || !summary.isEmpty || requested), drafts: drafts, summary: summary,
                draftsLabel: String(localized: "下書き\(drafts)件"),
                hint: String(localized: "下書き\(drafts)件と一緒に送信します。")))
    }

    private static func item(_ comment: DocComment, rev: Int) -> CommentItem {
        var meta: [String] = []
        if comment.anchor == nil { meta.append(String(localized: "文書全体")) }
        if comment.rev != rev { meta.append(String(localized: "第\(comment.rev)版")) }
        return CommentItem(
            id: comment.id, rev: comment.rev, state: comment.state.rawValue, exact: comment.anchor?.exact, prefix: comment.anchor?.prefix,
            body: comment.body, meta: meta.joined(separator: " · "),
            replies: comment.replies.map { ReplyItem(author: $0.author == .agent ? String(localized: "セッション") : String(localized: "自分"), body: $0.body, draft: $0.state == .draft) })
    }

    /// 欄の文字。JS に直書きせず、画面の catalog に載せる
    private static var labels: [String: String] {
        [
            "draft": String(localized: "下書き"),
            "open": String(localized: "未解決"),
            "resolved": String(localized: "解決済み"),
            "notFound": String(localized: "引用した所が見つかりません"),
            "others": String(localized: "そのほかのコメント"),
            "comment": String(localized: "コメント"),
            "wholeDocument": String(localized: "文書全体へのコメント"),
            "reply": String(localized: "返信"),
            "addDraft": String(localized: "下書きに追加"),
            "cancel": String(localized: "キャンセル"),
            "resolve": String(localized: "解決"),
            "reopen": String(localized: "未解決に戻す"),
            "delete": String(localized: "削除"),
            "show": String(localized: "表示"),
            "hide": String(localized: "隠す"),
            "sending": String(localized: "送信しています…"),
            "submitReview": String(localized: "レビューを送信"),
            "openReview": String(localized: "レビューを送信…"),
            "summary": String(localized: "レビューの総括"),
            "summaryOnly": String(localized: "総括だけを送信します。"),
            "summaryRequired": String(localized: "総括を書くか、コメントを下書きに追加すると送信できます。"),
            "sendHelp": String(localized: "送信（⌘↩）"),
        ]
    }

    // MARK: 見た目と動き

    /// 色はシステムの色、余白と角丸は `Space`・`Radius` の値。html の文書にも置くので、文字の書式は自前で持つ
    static var style: String {
        """
        .tb-threads{font:14px/1.6 -apple-system,BlinkMacSystemFont,"Hiragino Sans",sans-serif;color:CanvasText;margin:\(Int(Space.row))px 0 \(Int(Space.block))px;display:flex;flex-direction:column;gap:\(Int(Space.row))px;text-align:left}
        .tb-markdown .tb-threads{font-size:var(--tb-size,14px)}
        .tb-markdown .tb-threads-end{max-width:760px;margin:0 auto}
        .tb-threads-title{font-weight:600;margin:\(Int(Space.section))px 0 0}
        .tb-thread{border:1px solid rgba(127,127,127,.3);border-radius:\(Int(Radius.card))px;background:Canvas;overflow:hidden}
        .tb-thread.tb-draft{border-style:dashed}
        .tb-thread.tb-composer{border-color:color-mix(in srgb,AccentColor 55%,transparent)}
        .tb-thread-item{padding:\(Int(Space.row))px \(Int(Space.card))px}
        .tb-thread-item+.tb-thread-item{border-top:1px solid rgba(127,127,127,.18)}
        .tb-thread-head{display:flex;gap:\(Int(Space.inline))px;align-items:center;flex-wrap:wrap;font-size:.86em;color:GrayText;margin-bottom:2px}
        .tb-thread-head .tb-push{margin-left:auto;display:flex;gap:\(Int(Space.inline))px}
        .tb-state-open{color:#c56a00;font-weight:600} .tb-state-resolved{color:#248a3d;font-weight:600}
        @media (prefers-color-scheme: dark){.tb-state-open{color:#ff9f0a}.tb-state-resolved{color:#30d158}}
        .tb-thread-quote{font-size:.9em;color:GrayText;border-left:2px solid rgba(255,149,0,.6);padding-left:\(Int(Space.row))px;margin:2px 0 \(Int(Space.inline))px;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden;white-space:pre-wrap}
        .tb-thread-body{white-space:pre-wrap;overflow-wrap:anywhere}
        .tb-thread-folded{display:flex;gap:\(Int(Space.row))px;align-items:center;padding:\(Int(Space.inline))px \(Int(Space.card))px;font-size:.86em;color:GrayText}
        .tb-thread-folded .tb-thread-quote{flex:1;min-width:0;margin:0;-webkit-line-clamp:1}
        .tb-thread textarea,.tb-review-panel textarea{box-sizing:border-box;width:100%;font:inherit;color:inherit;background:Canvas;border:1px solid rgba(127,127,127,.4);border-radius:\(Int(Radius.control))px;padding:\(Int(Space.inline))px \(Int(Space.row))px;resize:vertical}
        .tb-thread .tb-actions,.tb-review-panel .tb-actions{margin-top:\(Int(Space.inline))px}
        .tb-link{all:unset;cursor:pointer;color:LinkText;font-size:.86em} .tb-link:focus-visible{outline:2px solid AccentColor}
        .tb-link:disabled{opacity:.45;cursor:default}
        .tb-bar-inner{display:flex;gap:\(Int(Space.block))px;align-items:center;max-width:760px;margin:0 auto;position:relative}
        .tb-bar-inner>#tb-bar-forms{flex:1 1 auto;min-width:0} #tb-bar-forms:empty,#tb-bar-review:empty{display:none}
        #tb-bar-review{flex:none;display:flex;gap:\(Int(Space.row))px;align-items:center}
        .tb-bar-inner .tb-button,.tb-bar-inner .tb-chip{white-space:nowrap}
        .tb-review-panel{position:absolute;left:0;bottom:calc(100% + \(Int(Space.row) * 2)px);width:min(420px,100%);box-sizing:border-box;padding:\(Int(Space.card))px;border-radius:\(Int(Radius.card))px;background:Canvas;border:1px solid rgba(127,127,127,.35);box-shadow:0 6px 24px rgba(0,0,0,.18)}
        .tb-review-panel .tb-thread-head{font-size:1em;color:CanvasText;font-weight:600}
        """
    }

    /// スレッドの描画と操作の受け渡し。`__tbThreads.set(payload)` で描き直す（書きかけの入力欄と返信は残す）。
    /// 置き場は `__tb.rangeFor`（引用の検索）で決めるので、`DocumentWebController.bridgeScript` の後に読む
    static let script = """
        (function(){
        const T = window.__tbThreads = { data: null, composer: null, replies: {}, unfolded: {}, busy: {}, errors: {}, summary: null, panel: false, summaryTimer: null };
        function post(m){ if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.tb) window.webkit.messageHandlers.tb.postMessage(m); }
        function el(tag, cls, text){ const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; }
        function L(k){ return (T.data && T.data.labels[k]) || k; }
        function writable(){ return T.data && T.data.canWrite && !T.data.blocked; }
        function button(label, cls, action){ const b = el('button', cls || 'tb-button', label); b.type = 'button'; b.addEventListener('click', action); return b; }
        function pending(){
          const c = T.composer;
          post({ type: 'threadsPending', composer: c ? c.text : null, replies: Object.values(T.replies).some(t => t.trim()), state: JSON.stringify({ composer: c, replies: T.replies }) });
        }
        // 引用の終わりを含むブロック。li は中の末尾に、表と pre はその後に置く（ul・tr の直下に置くと組みが崩れる）
        function place(range){
          let node = range.endContainer; let e = node.nodeType === 1 ? node : node.parentElement;
          if (!e) return null;
          const li = e.closest('li'); if (li) return { el: li, inside: true };
          const fixed = e.closest('table,pre'); if (fixed) return { el: fixed, inside: false };
          while (e && e !== document.body && e.tagName !== 'MAIN') {
            const d = getComputedStyle(e).display;
            if (d === 'block' || d === 'list-item' || d === 'flex' || d === 'grid' || d === 'table') return { el: e, inside: false };
            e = e.parentElement;
          }
          return null;
        }
        function containerFor(spot, map){
          let box = map.get(spot.el); if (box) return box;
          box = el('div', 'tb-threads'); box.dataset.tbUi = 'threads';
          if (spot.inside) spot.el.append(box); else spot.el.insertAdjacentElement('afterend', box);
          map.set(spot.el, box); return box;
        }
        function spotFor(exact, prefix){
          if (!exact || !window.__tb || !__tb.rangeFor) return null;
          const r = __tb.rangeFor(exact, prefix || ''); return r ? place(r) : null;
        }
        function head(c){
          const h = el('div', 'tb-thread-head');
          h.append(el('span', 'tb-state-' + c.state, L(c.state)));
          if (c.meta) h.append(el('span', null, c.meta));
          return h;
        }
        function failure(key, parent){ if (T.errors[key]) parent.append(el('div', 'tb-error', T.errors[key])); }
        function thread(c, located){
          const card = el('section', 'tb-thread' + (c.state === 'draft' ? ' tb-draft' : ''));
          card.dataset.tbThread = String(c.id);
          if (c.state === 'resolved' && !T.unfolded[c.id]) {
            const row = el('div', 'tb-thread-folded');
            row.append(el('span', 'tb-state-resolved', L('resolved')));
            row.append(el('span', 'tb-thread-quote', c.exact || c.body));
            row.append(button(L('show'), 'tb-link', () => { T.unfolded[c.id] = true; render(); }));
            card.append(row); return card;
          }
          const first = el('div', 'tb-thread-item');
          const h = head(c); if (c.exact && !located && c.rev === T.data.rev) h.append(el('span', null, L('notFound')));
          const tools = el('span', 'tb-push'); const live = writable() && !T.busy['c' + c.id];
          if (c.state === 'resolved') tools.append(button(L('hide'), 'tb-link', () => { delete T.unfolded[c.id]; render(); }));
          if (c.state === 'draft') { const d = button(L('delete'), 'tb-link', () => post({ type: 'deleteComment', commentID: c.id })); d.disabled = !live; tools.append(d); }
          if (c.state === 'open') { const r = button(L('resolve'), 'tb-link', () => act(c, { type: 'resolveComment', commentID: c.id, resolved: true })); r.disabled = !live; tools.append(r); }
          if (c.state === 'resolved') { const r = button(L('reopen'), 'tb-link', () => act(c, { type: 'resolveComment', commentID: c.id, resolved: false })); r.disabled = !live; tools.append(r); }
          h.append(tools); first.append(h);
          if (c.exact && !located) first.append(el('div', 'tb-thread-quote', c.exact));
          first.append(el('div', 'tb-thread-body', c.body));
          failure('c' + c.id, first);
          card.append(first);
          for (const r of c.replies) {
            const item = el('div', 'tb-thread-item'); const rh = el('div', 'tb-thread-head');
            rh.append(el('span', null, r.author)); if (r.draft) rh.append(el('span', 'tb-chip', L('draft')));
            item.append(rh, el('div', 'tb-thread-body', r.body)); card.append(item);
          }
          if (c.state !== 'draft' && writable()) card.append(replyArea(c));
          return card;
        }
        function act(c, message){ T.busy['c' + c.id] = true; T.errors['c' + c.id] = null; render(); post(message); }
        function replyArea(c){
          const item = el('div', 'tb-thread-item');
          if (T.replies[c.id] == null) { item.append(button(L('reply'), 'tb-link', () => { T.replies[c.id] = ''; render(); focus('[data-tb-reply="' + c.id + '"]'); })); return item; }
          const area = el('textarea'); area.rows = 2; area.value = T.replies[c.id]; area.dataset.tbReply = String(c.id); area.setAttribute('aria-label', L('reply'));
          const busy = !!T.busy['r' + c.id];
          const add = button(busy ? L('sending') : L('addDraft'), 'tb-button tb-primary', () => sendReply(c)); add.title = L('sendHelp');
          add.disabled = busy || !area.value.trim();
          area.addEventListener('input', () => { T.replies[c.id] = area.value; add.disabled = busy || !area.value.trim(); pending(); });
          area.addEventListener('keydown', e => { if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) { e.preventDefault(); sendReply(c); } });
          item.append(area); failure('r' + c.id, item);
          const actions = el('div', 'tb-actions');
          actions.append(button(L('cancel'), null, () => { delete T.replies[c.id]; T.errors['r' + c.id] = null; render(); pending(); }), add);
          item.append(actions); return item;
        }
        function sendReply(c){
          const text = T.replies[c.id]; if (!text || !text.trim() || T.busy['r' + c.id] || !writable()) return;
          T.busy['r' + c.id] = true; T.errors['r' + c.id] = null; render();
          post({ type: 'replyComment', commentID: c.id, body: text });
        }
        function composerCard(){
          const c = T.composer; const card = el('section', 'tb-thread tb-composer'); card.dataset.tbComposer = '1';
          const item = el('div', 'tb-thread-item');
          if (c.anchor) item.append(el('div', 'tb-thread-quote', c.anchor.exact)); else item.append(el('div', 'tb-thread-head', L('wholeDocument')));
          const area = el('textarea'); area.rows = 3; area.value = c.text; area.setAttribute('aria-label', L('comment')); area.dataset.tbComposerText = '1';
          const busy = !!T.busy['add'];
          const add = button(busy ? L('sending') : L('addDraft'), 'tb-button tb-primary', sendComposer); add.title = L('sendHelp');
          add.disabled = busy || !c.text.trim() || !writable();
          area.addEventListener('input', () => { c.text = area.value; add.disabled = busy || !c.text.trim() || !writable(); pending(); });
          area.addEventListener('keydown', e => { if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) { e.preventDefault(); sendComposer(); } });
          item.append(area); failure('add', item);
          const actions = el('div', 'tb-actions');
          actions.append(button(L('cancel'), null, () => T.closeComposer()), add);
          item.append(actions); card.append(item); return card;
        }
        function sendComposer(){
          const c = T.composer; if (!c || !c.text.trim() || T.busy['add'] || !writable()) return;
          T.busy['add'] = true; T.errors['add'] = null; render();
          post({ type: 'addComment', anchor: c.anchor, body: c.text });
        }
        function focus(selector){ requestAnimationFrame(() => { const e = document.querySelector(selector); if (e) { e.focus(); e.scrollIntoView({ block: 'nearest', behavior: 'smooth' }); } }); }
        function render(){
          document.querySelectorAll('[data-tb-ui="threads"]').forEach(e => e.remove());
          const end = document.getElementById('tb-threads-end'); if (!end || !T.data) return;
          end.replaceChildren();
          const boxes = new Map(), others = [];
          for (const c of T.data.comments) {
            const spot = c.rev === T.data.rev ? spotFor(c.exact, c.prefix) : null;
            if (spot) containerFor(spot, boxes).append(thread(c, true)); else others.push(c);
          }
          if (T.composer) {
            const spot = T.composer.anchor ? spotFor(T.composer.anchor.exact, T.composer.anchor.prefix) : null;
            if (spot) containerFor(spot, boxes).append(composerCard());
          }
          const floating = !!T.composer && !document.querySelector('[data-tb-composer]');
          if (others.length || floating) {
            const box = el('div', 'tb-threads');
            if (others.length) box.append(el('h2', 'tb-threads-title', L('others')));
            for (const c of others) box.append(thread(c, false));
            if (floating) box.append(composerCard());
            end.append(box);
          }
          renderReview();
        }
        // 帯のレビューの区画。総括は書いたら少し待って native が下書きに保存する（開き直しても残る）
        function renderReview(){
          const section = document.getElementById('tb-bar-review'); if (!section) return;
          section.replaceChildren();
          const r = T.data && T.data.review;
          if (r && r.shown) {
            if (T.summary == null) T.summary = r.summary;
            const busy = !!T.busy['review'];
            if (r.drafts > 0) section.append(el('span', 'tb-chip tb-accent', r.draftsLabel));
            const toggle = button(L('openReview'), 'tb-button', () => { T.panel = !T.panel; renderReview(); if (T.panel) focus('#tb-review-summary'); });
            toggle.setAttribute('aria-expanded', T.panel ? 'true' : 'false'); toggle.disabled = busy;
            section.append(toggle);
            if (T.panel) {
              const panel = el('div', 'tb-review-panel'); panel.dataset.tbUi = 'review';
              panel.append(el('div', 'tb-thread-head', L('submitReview')));
              const area = el('textarea'); area.id = 'tb-review-summary'; area.rows = 4; area.value = T.summary; area.setAttribute('aria-label', L('summary')); area.placeholder = L('summary');
              const ready = () => r.drafts > 0 || T.summary.trim().length > 0;
              const hint = el('span', 'tb-hint', T.errors['review'] || T.data.blocked || (ready() ? (r.drafts > 0 ? r.hint : L('summaryOnly')) : L('summaryRequired')));
              if (T.errors['review']) hint.classList.add('tb-error');
              const send = button(busy ? L('sending') : L('submitReview'), 'tb-button tb-primary', submit); send.title = L('sendHelp');
              send.disabled = busy || !ready() || !writable();
              area.addEventListener('input', () => {
                T.summary = area.value; send.disabled = busy || !ready() || !writable();
                if (!T.errors['review'] && !T.data.blocked) hint.textContent = ready() ? (r.drafts > 0 ? r.hint : L('summaryOnly')) : L('summaryRequired');
                clearTimeout(T.summaryTimer); T.summaryTimer = setTimeout(() => post({ type: 'reviewSummary', summary: T.summary }), 800);
              });
              area.addEventListener('keydown', e => { if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) { e.preventDefault(); submit(); } });
              panel.append(area);
              const actions = el('div', 'tb-actions'); actions.append(hint, button(L('cancel'), null, () => { T.panel = false; renderReview(); }), send);
              panel.append(actions); section.append(panel);
            }
          } else {
            T.panel = false;
          }
          if (window.__tbBar) __tbBar.sync();
        }
        function submit(){
          const r = T.data && T.data.review; if (!r || T.busy['review'] || !writable()) return;
          if (!(r.drafts > 0 || (T.summary || '').trim())) return;
          clearTimeout(T.summaryTimer);
          T.busy['review'] = true; T.errors['review'] = null; renderReview();
          post({ type: 'submitReview', summary: T.summary || '' });
        }
        T.set = function(data){ T.data = data; __tbLive.apply(refresh); };
        // 頁を読み込み直したとき、前の頁で書きかけたコメントと返信を戻す（set の前に 1 回だけ）
        T.restore = function(state){
          T.restored = true;
          if (!state) return;
          if (state.composer && !T.composer) T.composer = state.composer;
          Object.assign(T.replies, state.replies || {});
        };
        function refresh(){ render(); pending(); }
        // 選んだ所の下に入力欄を開く（anchor が無ければ末尾）。書きかけがあれば差し替えず、その欄へ送る
        T.compose = function(anchor){
          if (T.composer && T.composer.text.trim()) { focus('[data-tb-composer-text]'); return false; }
          T.composer = { anchor: anchor, text: '' }; T.errors['add'] = null;
          if (window.getSelection()) window.getSelection().removeAllRanges();
          render(); pending(); focus('[data-tb-composer-text]'); return true;
        };
        T.closeComposer = function(){ T.composer = null; T.errors['add'] = null; render(); pending(); };
        T.result = function(kind, id, error){
          if (kind === 'add') { T.busy['add'] = false; T.errors['add'] = error; if (!error) T.composer = null; }
          else if (kind === 'reply') { T.busy['r' + id] = false; T.errors['r' + id] = error; if (!error) delete T.replies[id]; }
          else if (kind === 'comment') { T.busy['c' + id] = false; T.errors['c' + id] = error; }
          else if (kind === 'review') { T.busy['review'] = false; T.errors['review'] = error; if (!error) { T.summary = null; T.panel = false; } }
          render(); pending();
        };
        })();
        """
}

/// 本文のスレッドでした操作。JS の `postMessage` の中身から読む（読めない中身は捨てる）
enum DocumentThreadAction: Equatable {
    case add(anchor: CommentAnchor?, body: String)
    case reply(commentID: Int64, body: String)
    case resolve(commentID: Int64, resolved: Bool)
    /// 下書きの削除。確認は native のダイアログで挟む
    case delete(commentID: Int64)
    case saveSummary(String)
    case submitReview(summary: String)

    init?(message body: [String: Any]) {
        let id = (body["commentID"] as? NSNumber)?.int64Value
        switch body["type"] as? String {
        case "addComment":
            guard let text = body["body"] as? String else { return nil }
            let anchor = (body["anchor"] as? [String: Any]).flatMap { a -> CommentAnchor? in
                guard let exact = a["exact"] as? String, !exact.isEmpty else { return nil }
                return CommentAnchor(exact: exact, prefix: a["prefix"] as? String ?? "", suffix: a["suffix"] as? String ?? "")
            }
            self = .add(anchor: anchor, body: text)
        case "replyComment":
            guard let id, let text = body["body"] as? String else { return nil }
            self = .reply(commentID: id, body: text)
        case "resolveComment":
            guard let id, let resolved = body["resolved"] as? Bool else { return nil }
            self = .resolve(commentID: id, resolved: resolved)
        case "deleteComment":
            guard let id else { return nil }
            self = .delete(commentID: id)
        case "reviewSummary":
            guard let text = body["summary"] as? String else { return nil }
            self = .saveSummary(text)
        case "submitReview":
            self = .submitReview(summary: body["summary"] as? String ?? "")
        default:
            return nil
        }
    }
}
