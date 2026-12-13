import Foundation
import WebKit

/// All mutations go through the official page's existing controls. A missing
/// control or an unconfirmed result is an error, never an optimistic success.
@MainActor
enum DYChatWebBridge {
    enum Action: String { case pin, unpin, delete }
    enum BridgeError: Error { case unavailable }

    static func snapshot(_ web: WKWebView, headerInset: CGFloat = 72) async -> DYChatChromeSnapshot? {
        guard let text = try? await web.callAsyncJavaScript(
            "document.documentElement.style.setProperty('--dd-header-inset', inset+'px'); return " + snapshotJS,
            arguments: ["inset": headerInset], contentWorld: .page) as? String,
              let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(DYChatChromeSnapshot.self, from: data)
    }

    /// 键盘弹出 / 收起时聊天网页会变矮 / 变高。浏览器默认按顶部对齐，变矮后最新几条消息就掉到输入框后面去了。
    /// 这里给消息列表挂一个尺寸监听：高度一变，就滚回「离底部同样远」的位置（停在最底就还在最底）。
    /// 只动滚动位置，不改消息内容；每个列表元素只挂一次。
    static func keepBottomAnchored(_ web: WKWebView) async {
        let status = (try? await web.callAsyncJavaScript(bottomAnchorJS, arguments: [:], contentWorld: .page)) as? String ?? "failed"
        // 真实网页的列表结构只能在真机上见到：状态变了记一笔（已挂上 / 找不到列表 / 网页自己会贴底）
        if status != "on", status != lastAnchorStatus {
            lastAnchorStatus = status
            DYLiveModel.log("DDCHATKB anchor " + status)
        }
    }
    private static var lastAnchorStatus = ""

    static let bottomAnchorJS = #"""
    const wrap = document.querySelector('[class*="messageMessageListwrapper"]');
    const list = wrap && [wrap, ...wrap.querySelectorAll('div')].find(e => /auto|scroll/.test(getComputedStyle(e).overflowY));
    if (!list) return 'no-list';
    if (list.__ddBottomAnchor) return 'on';
    // 倒序排列的列表浏览器自己就贴着底，不用管（它的滚动位置是反的，按下面的算法会算错）
    if (getComputedStyle(list).flexDirection === 'column-reverse') return 'reverse';
    list.__ddBottomAnchor = true;
    let height = list.clientHeight, gap = list.scrollHeight - list.scrollTop - height;
    list.addEventListener('scroll', () => {
      // 高度正在变的那一下（浏览器自己夹了一次滚动位置）不记，等尺寸监听处理完
      if (list.clientHeight === height) gap = list.scrollHeight - list.scrollTop - height;
    }, {passive: true});
    new ResizeObserver(() => {
      if (list.clientHeight === height) return;
      height = list.clientHeight;
      list.scrollTop = Math.max(0, list.scrollHeight - height - gap);
    }).observe(list);
    return 'installed';
    """#

    static func options(_ web: WKWebView, id: String) async throws -> [DYChatOption] {
        let text = try await web.callAsyncJavaScript(helpersJS + optionsJS, arguments: ["id": id], contentWorld: .page)
        guard let text = text as? String, let data = text.data(using: .utf8) else {
            DYLiveModel.log("DDCHATOPT none id=\(id.prefix(40))")
            throw BridgeError.unavailable
        }
        if let diag = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["diag"] as? String {
            DYLiveModel.log("DDCHATOPT fail id=\(id.prefix(40)) \(diag.prefix(1500))")
            // 大群（几百人）网页头部没有设置入口，点群头像只会去群主页：改读会话列表的右键菜单（置顶 / 免打扰等）
            let menu = try await web.callAsyncJavaScript(helpersJS + listMenuJS, arguments: ["id": id, "pick": ""], contentWorld: .page)
            guard let menu = menu as? String, let md = menu.data(using: .utf8),
                  let rows = try? JSONDecoder().decode([DYChatOption].self, from: md), !rows.isEmpty else {
                DYLiveModel.log("DDCHATOPT menu-fail id=\(id.prefix(40)) raw=\(String(describing: menu).prefix(300))")
                throw BridgeError.unavailable
            }
            DYLiveModel.log("DDCHATOPT menu ok id=\(id.prefix(40)) rows=\(rows.map { "\($0.title)=\($0.checked.map(String.init) ?? "-")" }.joined(separator: "|"))")
            return rows
        }
        let rows = try JSONDecoder().decode([DYChatOption].self, from: data)
        DYLiveModel.log("DDCHATOPT ok id=\(id.prefix(40)) rows=\(rows.map(\.title).joined(separator: "|"))")
        return rows
    }

    static func performOption(_ option: DYChatOption, web: WKWebView, id: String) async throws {
        if option.id.hasPrefix("menu:") {
            let r = try await web.callAsyncJavaScript(helpersJS + listMenuJS,
                arguments: ["id": id, "pick": String(option.id.dropFirst(5))], contentWorld: .page)
            DYLiveModel.log("DDCHATOPT menu perform \(option.title) -> \(String(describing: r))")
            guard r as? Bool == true else { throw BridgeError.unavailable }
            return
        }
        let result = try await web.callAsyncJavaScript(helpersJS + performOptionJS,
            arguments: ["id": id, "optionID": option.id, "title": option.title], contentWorld: .page)
        guard result as? Bool == true else { throw BridgeError.unavailable }
    }

    static func closeOptions(_ web: WKWebView, id: String) async {
        _ = try? await web.callAsyncJavaScript(helpersJS + """
        if (window.__ddNativeChatID === id && document.querySelector('[class*="conversationConversationInfoopen"]')) {
            invoke(infoToggle());
        }
        window.__ddChatOptions = null;
        """, arguments: ["id": id], contentWorld: .page)
    }

    static func change(_ row: DYConversationRow, action: Action, web: WKWebView) async throws {
        let result = try await web.callAsyncJavaScript(helpersJS + conversationActionJS,
            arguments: ["id": row.id, "name": row.name, "avatar": row.avatar ?? "",
                        "stranger": row.stranger, "action": action.rawValue], contentWorld: .page)
        guard result as? Bool == true else { throw BridgeError.unavailable }
    }

    static let snapshotJS = #"""
    (() => {
      const header = document.querySelector('[class*="RightPanelHeaderconvHeader"]');
      if (!header || !window.__ddNativeChatID) return null;
      const streak = header.querySelector('[class*="commonStreakstreakContainer"]');
      const input = document.querySelector('[class*="messageMsgInputinputRow"]');
      const r = input?.getBoundingClientRect();
      if (r?.height > 0) document.documentElement.style.setProperty('--dd-composer-inset', (innerHeight-r.top+16)+'px');
      return JSON.stringify({
        id: window.__ddNativeChatID,
        streak: streak ? {text: streak.textContent.trim(), icon: streak.querySelector('img')?.src || null} : null
      });
    })()
    """#

    static let helpersJS = #"""
    const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
    const props = e => e && e[Object.keys(e).find(k => k.startsWith('__reactProps'))];
    const invoke = (e, event = 'onClick') => {
      if (!e) return false;
      const handler = props(e)?.[event];
      if (typeof handler === 'function') {
        handler({target:e,currentTarget:e,button:event === 'onContextMenu' ? 2 : 0,
          clientX:24,clientY:100,pageX:24,pageY:100,
          stopPropagation(){},preventDefault(){},nativeEvent:{stopImmediatePropagation(){},preventDefault(){}}});
        return true;
      }
      if (event === 'onClick') { e.dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true})); return true; }
      e.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true,button:2,clientX:24,clientY:100}));
      return true;
    };
    // 单聊用头部「更多」图标开关设置面板；群聊头部没有这个图标，改点头部的群名区域
    const infoToggle = () => document.getElementById('ei-conversation-header-title-bar')
      || document.getElementById('ei-conversation-header-info')?.querySelector('[class*="RightPanelHeaderuser"]');
    // 群聊点群名打开的是另一种面板（class 跟单聊不同）：标准行找不到时，按「消息免打扰 / 置顶聊天」文字反推出那一列设置行
    const rowsByText = () => {
      const leaf = [...document.querySelectorAll('div,span,p')].find(e => e.children.length === 0
        && /^(消息免打扰|置顶聊天|聊天置顶|免打扰)$/.test(e.textContent.trim()) && e.getClientRects().length);
      if (!leaf) return [];
      for (let a = leaf; a && a !== document.body; a = a.parentElement) {
        const sibs = a.parentElement ? [...a.parentElement.children] : [];
        if (sibs.length >= 2 && sibs.filter(x => x.textContent.trim()).length >= 2) return sibs.filter(x => x.textContent.trim());
      }
      return [];
    };
    const optionRows = () => {
      const std = [...document.querySelectorAll('[class*="conversationConversationInfoopen"] [class*="ConversationInfoConversationInfoItemitemContainer"]')];
      return std.length ? std : rowsByText();
    };
    const optionTitle = e => (e.querySelector('[class*="ConversationInfoConversationInfoItemleftArea"]')
      || [...e.querySelectorAll('div,span,p')].find(x => x.children.length === 0 && x.textContent.trim()) || e)?.textContent?.trim() || '';
    const switchOf = e => e.querySelector('input[role="switch"], input[type="checkbox"], [role="switch"], [class*="semi-switch"]');
    const isChecked = c => c.tagName === 'INPUT' ? c.checked
      : (c.getAttribute('aria-checked') === 'true' || /checked/.test(typeof c.className === 'string' ? c.className : ''));
    """#

    static let optionsJS = #"""
    if (window.__ddNativeChatID !== id) return null;
    // 群聊头部结构跟单聊不一样，入口不止一个：按顺序挨个试，哪个点开面板就用哪个；
    // 面板开了但设置行还在加载（群聊要先拉成员）就多等一会
    const isOpen = () => !!document.querySelector('[class*="conversationConversationInfoopen"]') || rowsByText().length > 0;
    const header = document.querySelector('[class*="RightPanelHeaderconvHeader"]');
    const candidates = [infoToggle(),
      document.getElementById('ei-conversation-header-info'),
      ...(header ? [...header.querySelectorAll('*')].filter(e => typeof props(e)?.onClick === 'function') : [])]
      .filter((e, i, a) => e && a.indexOf(e) === i);
    let tried = 0;
    const classSet = () => new Set([...document.querySelectorAll('[class]')].flatMap(e => typeof e.className === 'string' ? e.className.split(/\s+/) : []));
    const before = classSet();
    if (!isOpen()) {
      // 先走 React 的 onClick，再补一遍真实指针事件序列（有的入口只认 mousedown/pointerup）
      const realClick = e => {
        const r = e.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
        for (const t of ['pointerover','pointerenter','mouseover','pointerdown','mousedown','pointerup','mouseup','click'])
          e.dispatchEvent(new (t.startsWith('pointer') ? PointerEvent : MouseEvent)(t, {bubbles:true,cancelable:true,clientX:x,clientY:y,button:0,pointerType:'mouse'}));
      };
      outer: for (const how of ['react','real']) {
        for (const c of candidates) {
          tried++;
          how === 'react' ? invoke(c) : realClick(c);
          for (let i=0; i<10 && !isOpen(); i++) await sleep(100);
          if (isOpen() || window.__ddNativeChatID !== id) break outer;
        }
      }
    }
    for (let i=0; i<40 && !optionRows().length; i++) await sleep(100);
    if (window.__ddNativeChatID !== id) return null;
    if (!optionRows().length) {
      // 打不开：把头部和面板的结构带回去写日志，下次直接看是哪一层变了
      const shape = (e, d) => !e ? '' : '<' + e.tagName.toLowerCase() + (e.id ? '#' + e.id : '')
        + (typeof e.className === 'string' && e.className ? '.' + e.className.split(/\s+/).slice(0, 2).join('.') : '')
        + (typeof props(e)?.onClick === 'function' ? '[click]' : '') + '>'
        + (d > 0 ? [...e.children].slice(0, 6).map(c => shape(c, d - 1)).join('') : '');
      const panel = document.querySelector('[class*="conversationConversationInfo"]');
      const added = [...classSet()].filter(c => !before.has(c)).slice(0, 40).join(',');
      const html = (header?.outerHTML || '').replace(/<svg[\s\S]*?<\/svg>/g, '<svg/>').replace(/<img[^>]*>/g, '<img/>')
        .replace(/ (style|data-[\w-]+)="[^"]*"/g, '').slice(0, 2500);
      const clicks = candidates.map(e => (typeof e.className === 'string' ? e.className.split(/\s+/)[0] : e.tagName) + '='
        + String(props(e)?.onClick || '').replace(/\s+/g, ' ').slice(0, 160)).join(' || ');
      const words = [...document.querySelectorAll('div,span')].filter(e => e.children.length === 0 && /(设置|免打扰|置顶|群聊|成员|退出)/.test(e.textContent))
        .slice(0, 15).map(e => e.textContent.trim().slice(0, 20)).join('|');
      return JSON.stringify({diag: 'tried=' + tried + ' open=' + isOpen() + ' added=' + added + ' words=' + words + ' clicks=' + clicks.slice(0, 900) + ' html=' + html
        + ' panel=' + shape(panel, 3).slice(0, 600)});
    }
    const map = new Map();
    const rows = optionRows().map((e,index) => {
      const title = optionTitle(e);
      const key = index + ':' + title;
      const control = switchOf(e);
      map.set(key,e);
      return {id:key,title,checked:control ? isChecked(control) : null,
        disabled:!!(control?.disabled || control?.getAttribute('aria-disabled') === 'true')};
    }).filter(r=>r.title && r.title !== '设置管理员');
    window.__ddChatOptions = {id,rows:map};
    return JSON.stringify(rows);
    """#

    static let performOptionJS = #"""
    const state = window.__ddChatOptions;
    if (window.__ddNativeChatID !== id || state?.id !== id) return false;
    const row = state.rows.get(optionID);
    if (!row?.isConnected || optionTitle(row) !== title) return false;
    const control = switchOf(row);
    if (control) {
      if (control.disabled || control.getAttribute('aria-disabled') === 'true') return false;
      const before = isChecked(control);
      control.click();
      for (let i=0; i<20; i++) {
        await sleep(100);
        if (window.__ddNativeChatID !== id) return false;
        const row2 = optionRows().find(e=>optionTitle(e) === title);
        const current = row2 && switchOf(row2);
        if (current && isChecked(current) !== before) return true;
      }
      return false;
    }
    const target = [row,...row.querySelectorAll('*')].find(e=>typeof props(e)?.onClick === 'function');
    return target ? invoke(target) : false;
    """#

    /// 会话列表右键菜单当设置用（大群网页没有设置面板）。pick=="" 读出菜单项；否则点中菜单里文字为 pick 的那项
    static let listMenuJS = #"""
    const conversationOf = e => {
      let f=e[Object.keys(e).find(k=>k.startsWith('__reactFiber'))];
      for(let i=0;f && i<8;i++,f=f.return) if(f.memoizedProps?.conversation) return f.memoizedProps.conversation;
      return null;
    };
    const find = () => [...document.querySelectorAll('[data-e2e="conversation-item"]')]
      .find(e => { const c = conversationOf(e); return c && 'conversation:' + c.id === id; }) || null;
    const wrap = document.querySelector('[class*="ConversationListwrapper"]');
    const scroll = wrap && [wrap,...wrap.querySelectorAll('div')].find(e=>e.scrollHeight>e.clientHeight+5);
    const oldScroll = scroll?.scrollTop;
    const items = () => [...document.querySelectorAll('[class*="ConversationItemMenumenuItem"],[role="menuitem"],.semi-dropdown-item')]
      .filter(e => e.getClientRects().length && e.textContent.trim());
    const close = () => document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}));
    const openMenu = async row => {
      close(); await sleep(80);
      invoke(row,'onContextMenu');
      for (let i=0;i<12 && !items().length;i++) await sleep(100);
      return items();
    };
    // 「取消置顶 / 取消免打扰」= 开着；「置顶 / 免打扰」= 关着。删除、标为未读这类不放进设置
    const toggle = t => {
      const m = t.match(/^(取消)?(置顶聊天|置顶|消息免打扰|免打扰)$/);
      if (!m) return null;
      return {title: m[2].includes('置顶') ? '置顶聊天' : '消息免打扰', on: !!m[1]};
    };
    document.documentElement.dataset.ddRowAction = 'true';
    try {
      let row = find();
      if (!row && scroll) {
        scroll.scrollTop=0;scroll.dispatchEvent(new Event('scroll',{bubbles:true}));
        for(let i=0;i<40 && !row;i++) {
          await sleep(150); row=find();
          if(row || scroll.scrollTop+scroll.clientHeight>=scroll.scrollHeight-2) break;
          scroll.scrollTop+=Math.max(200,scroll.clientHeight*0.8);
          scroll.dispatchEvent(new Event('scroll',{bubbles:true}));
        }
      }
      if (!row) return pick ? false : JSON.stringify({diag:'row-missing'});
      const list = await openMenu(row);
      const texts = list.map(e => e.textContent.trim());
      if (!pick) {
        const seen = new Set();
        const rows = texts.map(toggle).filter(t => t && !seen.has(t.title) && seen.add(t.title))
          .map(t => ({id:'menu:' + t.title, title:t.title, checked:t.on, disabled:false}));
        return rows.length ? JSON.stringify(rows) : JSON.stringify({diag:'menu=' + texts.join('|')});
      }
      const target = list.find(e => toggle(e.textContent.trim())?.title === pick);
      if (!target) return false;
      const was = toggle(target.textContent.trim()).on;
      invoke(target);
      // 状态以菜单文字为准：重开菜单看文字有没有翻过来
      for (let i=0;i<10;i++) {
        await sleep(200);
        const again = find(); if (!again) continue;
        const now = (await openMenu(again)).map(e => toggle(e.textContent.trim())).find(t => t?.title === pick);
        close();
        if (now && now.on !== was) return true;
      }
      return false;
    } finally {
      close();
      delete document.documentElement.dataset.ddRowAction;
      if(scroll && oldScroll !== undefined) {scroll.scrollTop=oldScroll;scroll.dispatchEvent(new Event('scroll',{bubbles:true}));}
    }
    """#

    static let conversationActionJS = #"""
    const conversationOf = e => {
      let f=e[Object.keys(e).find(k=>k.startsWith('__reactFiber'))];
      for(let i=0;f && i<8;i++,f=f.return) if(f.memoizedProps?.conversation) return f.memoizedProps.conversation;
      return null;
    };
    const matches = e => {
      if (!!e.closest('[class*="StrangerConversationList"]') !== stranger) return false;
      const c=conversationOf(e);
      if (id.startsWith('conversation:')) return c && 'conversation:'+c.id === id;
      return e.querySelector('[class="conversationConversationItemtitle"]')?.textContent?.trim() === name
        && (!avatar || e.querySelector('img')?.src === avatar);
    };
    const find = () => {
      const rows=[...document.querySelectorAll('[data-e2e="conversation-item"]')].filter(matches);
      return rows.length === 1 ? rows[0] : null;
    };
    const wrap = document.querySelector(stranger ? '[class*="StrangerConversationListlistWrapper"]' : '[class*="ConversationListwrapper"]');
    const scroll = wrap && [wrap,...wrap.querySelectorAll('div')].find(e=>e.scrollHeight>e.clientHeight+5);
    const oldScroll = scroll?.scrollTop;
    const scope = window.__ddAccountScope;
    let menu;
    document.documentElement.dataset.ddRowAction = 'true';
    try {
      let row=find();
      if (!row && scroll) {
        scroll.scrollTop=0;scroll.dispatchEvent(new Event('scroll',{bubbles:true}));
        for(let i=0;i<40 && !row;i++) {
          await sleep(150); row=find();
          if(row || scroll.scrollTop+scroll.clientHeight>=scroll.scrollHeight-2) break;
          scroll.scrollTop+=Math.max(200,scroll.clientHeight*0.8);
          scroll.dispatchEvent(new Event('scroll',{bubbles:true}));
        }
      }
      if (!row || window.__ddAccountScope !== scope) return false;
      const pinned=String(row.className).includes('isStickOnTop');
      if(action === 'pin' && pinned || action === 'unpin' && !pinned) return true;
      invoke(row,'onContextMenu');
      const wanted = action === 'pin' ? ['置顶','置顶聊天'] : action === 'unpin' ? ['取消置顶','取消置顶聊天'] : ['删除','删除会话','删除聊天'];
      for(let i=0;i<10 && !menu;i++) {
        await sleep(100);
        menu=[...document.querySelectorAll('[class*="ConversationItemMenumenuItem"],[role="menuitem"],.semi-dropdown-item')]
          .find(e=>wanted.includes(e.textContent.trim()));
      }
      if (!menu || !row.isConnected || !matches(row) || window.__ddAccountScope !== scope) return false;
      invoke(menu);
      if (action === 'delete') {
        // Only confirm the deletion requested by the native confirmation alert.
        for(let i=0;i<8;i++) {
          await sleep(100);
          const dialog=[...document.querySelectorAll('[role="dialog"],.semi-modal-content')].find(e=>/删除/.test(e.textContent));
          const confirm=dialog && [...dialog.querySelectorAll('button')].find(e=>['删除','确定','确认'].includes(e.textContent.trim()));
          if(confirm){invoke(confirm);break;}
          if(!find()) break;
        }
      }
      for(let i=0;i<25;i++) {
        await sleep(100);
        if(window.__ddAccountScope !== scope) return false;
        const current=find();
        if(action === 'delete' ? !current : current && String(current.className).includes('isStickOnTop') === (action === 'pin')) return true;
      }
      return false;
    } finally {
      document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}));
      delete document.documentElement.dataset.ddRowAction;
      if(scroll && oldScroll !== undefined) {scroll.scrollTop=oldScroll;scroll.dispatchEvent(new Event('scroll',{bubbles:true}));}
    }
    """#
}
